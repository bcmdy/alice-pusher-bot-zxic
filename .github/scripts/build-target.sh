#!/bin/sh
# 在 Linux 上完成 ARM/uClibc 交叉编译并校验产物。
# CI 与发布流程共用，避免两处构建逻辑漂移。
#
# 用法: .github/scripts/build-target.sh
#
# 注意：不使用 set -e。各个函数用显式的返回值与 || 处理错误，
# 以免 set -e 在条件上下文里静默退出、只留下 exit code 而无任何输出。
set -u

ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd) || exit 1
cd "$ROOT_DIR" || exit 1

TOOLCHAIN="toolchain/host/usr"
TARGET_TRIPLE="arm-buildroot-linux-uclibcgnueabi"
SYSROOT="$ROOT_DIR/$TOOLCHAIN/$TARGET_TRIPLE/sysroot"
GCC_LIB_PARENT="$ROOT_DIR/$TOOLCHAIN/lib/gcc/$TARGET_TRIPLE"
SDK_CC="$ROOT_DIR/$TOOLCHAIN/bin/${TARGET_TRIPLE}-gcc"
STRIP_BIN="$ROOT_DIR/$TOOLCHAIN/bin/${TARGET_TRIPLE}-strip"
READELF_BIN="$ROOT_DIR/$TOOLCHAIN/bin/${TARGET_TRIPLE}-readelf"

log() {
	echo "==> $*"
}

fail() {
	# 单行化，GitHub actions 的 annotation 只取第一行。
	msg=$(printf '%s' "$*" | tr '\n' ' ')
	echo "错误：$*" >&2
	echo "::error title=交叉编译失败::${msg}" >&2
	exit 1
}

report_failure() {
	echo "::error title=交叉编译失败::失败环节 ${1}" >&2
}

# 把因 core.symlinks=false 而被提交成普通文本的符号链接还原。
# 判据：普通文件、小于 200 字节、内容只有一行、且去掉换行后是同级已存在
# 的文件名。真正的库文件是 ELF，体积远大于 200 字节，不会被误判。
restore_symlink_stubs() {
	dir=$1
	[ -d "$dir" ] || return 0
	fixed=0
	for entry in "$dir"/*; do
		[ -f "$entry" ] || continue
		[ -L "$entry" ] && continue

		size=$(wc -c <"$entry" 2>/dev/null || echo 999999)
		[ "$size" -lt 200 ] || continue

		# 只接受单行、不含空白与斜杠的纯文件名。
		lines=$(wc -l <"$entry" 2>/dev/null || echo 9)
		[ "$lines" -eq 0 ] || continue

		target=$(tr -d '\r\n' <"$entry" 2>/dev/null)
		case "$target" in
		''|*/*|*' '*) continue ;;
		esac
		[ -e "$dir/$target" ] || continue

		rm -f "$entry"
		ln -s "$target" "$entry"
		fixed=$((fixed + 1))
	done
	if [ "$fixed" -gt 0 ]; then
		log "已还原 $fixed 个符号链接：$dir"
	fi
	return 0
}

resolve_toolchain() {
	log "检查工具链与 sysroot"

	[ -x "$SDK_CC" ] || fail "缺少交叉编译器：$SDK_CC"
	[ -x "$STRIP_BIN" ] || fail "缺少 strip：$STRIP_BIN"

	# 仓库以 core.symlinks=false 提交，toolchain 里原本的符号链接在
	# Windows 上被存成了内容为目标名的普通文本文件（十几个字节）。
	# Linux 检出后它们仍是文本，动态加载器与链接器都找不到对应库，
	# 典型报错是 cc1: libmpfr.so.4: cannot open shared object file。
	# 这里按文件内容把这些桩还原成真正的符号链接。
	restore_symlink_stubs "$ROOT_DIR/$TOOLCHAIN/lib"
	restore_symlink_stubs "$ROOT_DIR/$TOOLCHAIN/bin"
	restore_symlink_stubs "$ROOT_DIR/$TOOLCHAIN/$TARGET_TRIPLE/lib"

	for path in \
		"$SYSROOT/lib/ld-uClibc.so.0" \
		"$SYSROOT/lib/libc.so.0" \
		"$SYSROOT/lib/libc.so" \
		"$SYSROOT/lib/libpthread.so.0" \
		"$SYSROOT/lib/libgcc_s.so.1"; do
		[ -e "$path" ] || fail "sysroot 缺少：$path"
	done

	# make.sh 用 UCLIBC_RUNTIME_DIR/libgcc.a 做检查，实际位置在
	# host/usr/lib/gcc/<triple>/<version>/ 下，版本号不写死。
	LIBGCC_DIR=
	for candidate in "$GCC_LIB_PARENT"/*; do
		[ -d "$candidate" ] || continue
		if [ -f "$candidate/libgcc.a" ]; then
			LIBGCC_DIR=$candidate
			break
		fi
	done
	[ -n "$LIBGCC_DIR" ] || fail "找不到 libgcc.a（已查找：$GCC_LIB_PARENT）"

	log "sysroot:     $SYSROOT"
	log "libgcc 目录: $LIBGCC_DIR"

	# 仓库自带的 gcc 编译时 --with-sysroot 指向构建机路径，
	# 在本机/CI 上不存在，必须把 sysroot 显式传给 make.sh。
	#
	# UCLIBC_RUNTIME_DIR 保持指向 lib/gcc/<triple>/<version>：
	# make.sh 需要在那里找到 libgcc.a 才能通过前置检查。
	# 该目录也被 make.sh 用作 -B 搜索路径，其中的 crtbegin*.o 属于
	# 4.9.3 时代，和 CI 上较新的编译前端混用会导致链接失败。为此在
	# compile() 中把这些 crt 对象临时挪开，让前端用自己版本的那套。
	UCLIBC_SYSROOT="$SYSROOT"
	UCLIBC_RUNTIME_DIR="$LIBGCC_DIR"
	export UCLIBC_SYSROOT UCLIBC_RUNTIME_DIR
}

resolve_frontend() {
	# CC 需要同时满足两点：
	#   1. make.sh 用 $CC -print-file-name=include 定位内部头文件，结果必须存在；
	#   2. 编译产物要与仓库工具链 4.9.3 的 crt 对象、libgcc.a、ld.bfd 配套。
	#
	# 仓库自带的 4.9.3 gcc 满足第 2 点，但 sysroot 路径写死导致第 1 点失败；
	# 宿主较新的 gcc 满足第 1 点，却在混用 4.9.3 启动对象时链接失败。
	#
	# 因此优先用仓库 4.9.3 gcc，并显式把 -print-file-name=include 指向它
	# 自身存在的头文件目录（通过 CC_INCLUDE_DIR 覆盖），这样两处都满足。
	REPO_GCC_INCLUDE=$(find "$ROOT_DIR/$TOOLCHAIN/lib/gcc" -maxdepth 3 -type d -name include 2>/dev/null | head -n 1)

	if [ -n "${ALICE_FRONTEND_CC:-}" ]; then
		FRONTEND=$ALICE_FRONTEND_CC
		log "使用显式指定的编译前端：$FRONTEND"
	elif [ -x "$SDK_CC" ] && [ -n "$REPO_GCC_INCLUDE" ] && [ -d "$REPO_GCC_INCLUDE" ]; then
		FRONTEND=$SDK_CC
		log "使用仓库自带 gcc（与 crt/libgcc 版本一致）：$FRONTEND"
	elif command -v arm-linux-gnueabi-gcc >/dev/null 2>&1; then
		FRONTEND=$(command -v arm-linux-gnueabi-gcc)
		log "回退到宿主交叉前端：$FRONTEND"
	else
		fail "既没有可用的仓库 gcc，也没有 arm-linux-gnueabi-gcc"
	fi

	"$FRONTEND" --version 2>&1 | head -n 1

	# make.sh 把 CC_INCLUDE_DIR 写死为 $CC -print-file-name=include。
	# 仓库 gcc 因 sysroot 路径写死会返回字面量，这里覆盖成仓库内真实目录。
	if [ -n "$REPO_GCC_INCLUDE" ] && [ -d "$REPO_GCC_INCLUDE" ]; then
		include_dir=$REPO_GCC_INCLUDE
	else
		include_dir=$("$FRONTEND" -print-file-name=include 2>/dev/null)
	fi
	log "编译器头文件目录：$include_dir"
	if [ -z "$include_dir" ] || [ ! -d "$include_dir" ]; then
		fail "无法确定编译器内部头文件目录，实际得到 [$include_dir]"
	fi

	# make.sh 通过 CC_INCLUDE_DIR 指定编译器内部头文件目录，支持外部覆盖。
	CC_INCLUDE_DIR="$include_dir"
	export CC_INCLUDE_DIR

	# make.sh 读取的是环境变量 CC / SDK_CC / STRIP。
	CC="$FRONTEND"
	STRIP="$STRIP_BIN"
	export CC SDK_CC STRIP
}

# Ubuntu 的 gcc 默认开启 PIE，链接时会自动加 -pie，产出的 ET_DYN
# 在 uClibc 0.9.33 的 ld-uClibc 下不可靠。历史产物是 ET_EXEC，
# 因此需要显式关闭 PIE。老版本 gcc（如 4.9.3）不认识 -no-pie，
# 用「预处理」探测驱动是否接受该选项，避免真的链接：
# 交叉编译器的 linker 在 CI 上未必可用，链接探测会误判。
supports_no_pie() {
	if "$FRONTEND" -no-pie -E -x c /dev/null >/dev/null 2>&1; then
		return 0
	fi
	return 1
}

supports_no_fpie() {
	if "$FRONTEND" -fno-pie -E -x c /dev/null >/dev/null 2>&1; then
		return 0
	fi
	return 1
}

compile() {
	log "开始交叉编译"

	# 先删掉仓库内已入库的旧二进制。它们会让 verify() 在构建失败时
	# 依然通过（文件存在且是 ARM），从而把过期产物当成本次构建结果。
	rm -f "$ROOT_DIR/output/alice-pusher-bot" \
	      "$ROOT_DIR/output/alice-pusher-bot.run"
	rm -rf "$ROOT_DIR/output/lib" "$ROOT_DIR/.build"

	# 不使用 -flto：CI 的编译前端是较新的 gcc，而 -B 会把仓库工具链
	# 4.9.3 的 crtbegin.o/libgcc.a 塞进搜索路径，跨版本 LTO 插件不匹配
	# 时链接器会静默丢弃目标文件，表现为只链进 crt1.o 并报
	# "undefined reference to main"。关闭 LTO 只损失一点体积优化，
	# 换来跨版本可复现的链接结果。
	DEFAULT_OPT="-Os -ffunction-sections -fdata-sections -fno-unwind-tables -fno-asynchronous-unwind-tables"

	PIE_CFLAGS=
	if supports_no_fpie; then
		PIE_CFLAGS="-fno-pie"
	fi

	LDFLAGS="-Wl,--gc-sections"
	if supports_no_pie; then
		LDFLAGS="$LDFLAGS -no-pie"
		log "前端支持 -no-pie，已显式关闭 PIE"
	else
		log "前端不支持 -no-pie，依赖其默认非 PIE 行为"
	fi

	CFLAGS="$DEFAULT_OPT $PIE_CFLAGS"
	ENGINE_CFLAGS="$DEFAULT_OPT $PIE_CFLAGS"
	export CFLAGS ENGINE_CFLAGS LDFLAGS

	chmod +x make.sh tools/make_self_extract.sh
	# make.sh 用 readelf 校验产物，优先用工具链自带的那个，避免宿主版本差异。
	PATH="$ROOT_DIR/$TOOLCHAIN/bin:$PATH"
	export PATH

	log "执行 make.sh"
	# make.sh 的前置检查里有 need_exec readelf：它按 PATH 查找。
	# 工具链目录已加入 PATH，同时确认宿主也有 readelf 可用。
	if ! command -v readelf >/dev/null 2>&1; then
		fail "PATH 中没有 readelf，make.sh 的前置检查会失败（需要 binutils）"
	fi

	# 仓库自带的 gcc 4.9.3 是旧版构建的，其 cc1 依赖 libmpfr.so.4、
	# libgmp.so.10、libmpc.so.3 等特定版本宿主库，新版发行版未必提供。
	# 这些库随工具链一起入库在 host/usr/lib 下，这里加入动态库搜索路径。
	HOST_LIB_DIR="$ROOT_DIR/$TOOLCHAIN/lib"
	if [ -d "$HOST_LIB_DIR" ]; then
		LD_LIBRARY_PATH="$HOST_LIB_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
		export LD_LIBRARY_PATH
		log "动态库搜索路径已包含：$HOST_LIB_DIR"
	fi

	tmp_log=$(mktemp)
	sh ./make.sh >"$tmp_log" 2>&1
	rc=$?
	cat "$tmp_log"
	if [ "$rc" -ne 0 ]; then
		# 把 make.sh 自己打印的错误行提取出来，转成 annotation，
		# 这样即使没有日志下载权限也能看到根因。
		err_line=$(grep -m 1 '错误' "$tmp_log" 2>/dev/null | tr '\n' ' ')
		if [ -z "$err_line" ]; then
			err_line=$(tail -n 5 "$tmp_log" 2>/dev/null | tr '\n' ' ')
		fi
		rm -f "$tmp_log"
		fail "make.sh 失败，退出码 $rc。make.sh 输出：${err_line}"
	fi
	rm -f "$tmp_log"
	log "make.sh 返回 0"
}

verify() {
	log "校验产物"

	TARGET="$ROOT_DIR/output/alice-pusher-bot"
	RUNNER="$ROOT_DIR/output/alice-pusher-bot.run"
	TLS_LIB="$ROOT_DIR/output/lib/libbearssl.so.0"

	[ -f "$TARGET" ] || fail "缺少产物：$TARGET"
	[ -f "$RUNNER" ] || fail "缺少产物：$RUNNER"
	[ -f "$TLS_LIB" ] || fail "缺少产物：$TLS_LIB"

	# compile() 会先删除旧产物，因此走到这里必然来自本次构建。
	# 再做一次时间戳兜底：产物必须比脚本自身更新，防止有人改动流程后
	# 又把仓库内入库的旧二进制误当成构建结果。
	if [ "$TARGET" -ot "$0" ]; then
		fail "产物早于构建脚本，疑似仓库内入库的旧二进制而非本次构建结果"
	fi

	READELF=$READELF_BIN
	[ -x "$READELF" ] || READELF=readelf

	header=$("$READELF" -h "$TARGET")
	case "$header" in
	*"ARM"*) ;;
	*) fail "产物不是 ARM 架构" ;;
	esac
	case "$header" in
	*"ELF32"*) ;;
	*) fail "产物不是 ELF32" ;;
	esac
	# 与历史产物保持一致，拒绝意外产出的 PIE。
	case "$header" in
	*"EXEC (Executable file)"*) ;;
	*) fail "产物不是 ET_EXEC（可能被编译成 PIE），设备上可能无法启动" ;;
	esac

	dynamic=$("$READELF" -d "$TARGET")
	case "$dynamic" in
	*"libc.so.0"*) ;;
	*) fail "产物没有动态链接到 libc.so.0" ;;
	esac
	case "$dynamic" in
	*"libbearssl.so.0"*) ;;
	*) fail "产物没有声明私有 BearSSL 动态库" ;;
	esac
	case "$dynamic" in
	*"libgcc_s.so.1"*) ;;
	*) fail "产物没有使用目标系统的动态 libgcc_s" ;;
	esac

	program=$("$READELF" -l "$TARGET")
	case "$program" in
	*"/lib/ld-uClibc.so.0"*) ;;
	*) fail "产物没有使用 uClibc 动态加载器" ;;
	esac

	log "产物信息："
	ls -lh "$TARGET" "$RUNNER" "$TLS_LIB"

	log "校验通过"
}

main() {
	resolve_toolchain || { report_failure "resolve_toolchain"; exit 1; }
	resolve_frontend  || { report_failure "resolve_frontend"; exit 1; }
	compile           || { report_failure "compile"; exit 1; }
	verify            || { report_failure "verify"; exit 1; }
	echo "构建完成"
}

main "$@"
