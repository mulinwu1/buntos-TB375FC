#!/bin/bash
# SPDX-FileCopyrightText: 2026 buntOS contributors
# SPDX-License-Identifier: GPL-3.0-or-later
#
# build-test.sh와 같지만, 시험 장치 트리의 명령줄에서 modprobe.blacklist를 지운다.
# 그래서 패널·터치·GPU·Wi-Fi·소리 드라이버가 모두 올라온다(기기에 굽는 본 부트 이미지용).
# 장치 트리와 initramfs를 안에 넣은 커널을 만든다. 먼저 kernel/tb375fc/build.sh all과
# mkinitramfs.sh를 돌려 둔다. 공용 작업 트리를 잠깐 고치고 끝에 build.sh prepare로 되돌린다. out/은 시험용으로
# 남으니, 보통 커널이 필요하면 build.sh all을 다시 돌린다.
# 사용법: build-full.sh [출력 디렉터리]   (기본 저장소의 .handoff/tb375fc-test-kernel/images-full)
set -e
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/../../.." && pwd)
cd "$repo"
# 퓨즈 사본(lk-private.dtsi)은 저장소에 넣지 않고 주 체크아웃의 .handoff에 둔다. worktree에서 빌드해도 거기서 찾는다.
# 없으면 멈춘다: dts의 __has_include가 조용히 넘어가면 efuse와 LVTS가 뜨지 않아 CPU와 GPU의 열 보호가 없는 커널이 된다.
common=$(cd "$(git -c safe.directory='*' -C "$repo" rev-parse --path-format=absolute --git-common-dir)/.." && pwd)
private=$common/.handoff/tb375fc-test-kernel
if [[ ! -f "$private/lk-private.dtsi" ]]; then
	echo "멈춤: $private/lk-private.dtsi가 없다. gen_dts.py로 기기에서 만든다" >&2
	exit 1
fi
dest=${1:-$common/.handoff/tb375fc-test-kernel/images-full}
B=${BUNTOS_BUILD_DIR:-$HOME/buntos-build}/tb375fc; T=$B/linux-7.2.12-tb375fc; O=$B/out; K=$O/arch/arm64/boot; W=$B/test-kernel
mkdir -p "$W" "$dest"
restore() { kernel/tb375fc/build.sh prepare >/dev/null 2>&1 || true; }
trap restore EXIT
kernel/tb375fc/build.sh prepare 2>&1 | tail -n 1 | cut -c1-100
cpp -nostdinc -I "$private" -I "$T/arch/arm64/boot/dts/mediatek" -I "$T/arch/arm64/boot/dts" -I "$T/include" -I "$T/scripts/dtc/include-prefixes" \
	-undef -D__DTS__ -x assembler-with-cpp "$here/mt6897-lenovo-tb375fc-test.dts" 2>/dev/null >"$W/test.pre.dts"
# TEST_ROOTFLAGS를 주면 명령줄에 rootflags=로 넣는다. 같은 파티션의 다른 서브볼륨으로 켤 때 쓴다
[ -z "${TEST_ROOTFLAGS:-}" ] || sed -i "s/root=PARTLABEL=buntos /root=PARTLABEL=buntos rootflags=$TEST_ROOTFLAGS /" "$W/test.pre.dts"
# 시험 명령줄의 modprobe.blacklist를 통째로 지운다. 이게 패널·터치·GPU·Wi-Fi를 막고 있었다
sed -i 's/ modprobe\.blacklist=[^ "]*//' "$W/test.pre.dts"
# USB gadget console as a kernel console too: if it stops before userspace the
# text only reaches the panel, which cannot be read from another machine
sed -i 's/log_buf_len=1M /log_buf_len=1M console=ttyGS0 /' "$W/test.pre.dts"
# clear_page에서 반복되는 DABT를 잡기 위한 진단 옵션. DEBUG_PAGEALLOC은
# 해제된 페이지의 매핑을 지우고, page_poison은 해제된 페이지에독을 채워
# 잘못된 페이지를 다시 쓰는 쪽을 찾는다. 근본 원인을 찾은 뒤에는 뺀다.
# 명령줄은 bootargs = "console=tty0 ... 처럼 따옴표 바로 뒤에서 시작하므로
# 앞에 공백을 요구하지 않는다(공백을 넣으면 한 번도 안 걸린다).
sed -i 's/console=tty0 /console=tty0 debug_pagealloc=on page_poison=1 /' "$W/test.pre.dts"
grep -c 'debug_pagealloc=on' "$W/test.pre.dts" || true
grep -c 'console=ttyGS0' "$W/test.pre.dts" || true
grep -c 'modprobe.blacklist' "$W/test.pre.dts" || true
dtc -q -I dts -O dtb -i "$T/arch/arm64/boot/dts/mediatek" -o "$W/test.dtb" "$W/test.pre.dts"
fdtget -t s "$W/test.dtb" /chosen bootargs
if ! fdtget -p "$W/test.dtb" /chosen | grep -qx 'atag,devinfo'; then
	echo "멈춤: 시험 장치 트리에 퓨즈 사본이 없다" >&2
	exit 1
fi
python3 -I "$here/builtin-dtb.py" "$T" "$W/test.dtb"
"$T/scripts/config" --file "$O/.config" --set-str INITRAMFS_SOURCE "$B/images/initramfs.cpio.lz4" -e RD_LZ4
touch "$T/arch/arm64/kernel/tb375fc-dtb.S"
make -C "$T" O="$O" ARCH=arm64 LOCALVERSION= olddefconfig >/dev/null
make -C "$T" O="$O" ARCH=arm64 LOCALVERSION= -j"$(nproc)" Image 2>&1 | grep -E 'error|warning: .*(setup|tb375fc)|OBJCOPY' | tail -n 4
bsp/lenovo-tb375fc/boot/mkimages.sh --kernel "$K/Image" --dtb "$W/test.dtb" --initramfs "$B/images/initramfs.cpio.lz4" --out "$W/images" | tail -n 1
cp "$W/images/boot.img" "$W/test.dtb" "$dest/"
sha256sum "$dest/boot.img"
