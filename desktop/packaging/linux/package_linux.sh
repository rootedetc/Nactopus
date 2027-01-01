#!/bin/sh
# Assemble an AppDir and executable AppImage for Linux x86-64. The script
# bundles non-glibc private libraries copied from the build host and leaves
# host GPU drivers (Mesa/NVIDIA/Vulkan) to the OS. AppRun works with FUSE and
# extracted (AppImage --appimage-extract) execution.
set -eu

usage() {
    cat >&2 <<'EOF'
usage: package_linux.sh --binary <nactopus-installer> --helper <nactopus-helper> \
       --resources <staged-repo-resources> --out <dist-dir> \
       --appimagetool <appimagetool-x86_64.AppImage> [--sign-key <gpg-key-id>]
EOF
    exit 2
}
BINARY=
HELPER=
RESOURCES=
OUT=
APPIMAGETOOL=
SIGN_KEY=
while [ "$#" -gt 0 ]; do
    case "$1" in
        --binary) BINARY=$2; shift 2 ;;
        --helper) HELPER=$2; shift 2 ;;
        --resources) RESOURCES=$2; shift 2 ;;
        --out) OUT=$2; shift 2 ;;
        --appimagetool) APPIMAGETOOL=$2; shift 2 ;;
        --sign-key) SIGN_KEY=$2; shift 2 ;;
        *) usage ;;
    esac
done
[ -n "$BINARY" ] && [ -f "$BINARY" ] || { echo "missing --binary" >&2; exit 1; }
[ -n "$HELPER" ] && [ -f "$HELPER" ] || { echo "missing --helper" >&2; exit 1; }
[ -n "$RESOURCES" ] && [ -d "$RESOURCES" ] || { echo "missing --resources" >&2; exit 1; }
# The packaged app locates its release files through tools/deploy.py; fail
# before assembling an AppDir whose helper could never start.
[ -f "$RESOURCES/tools/deploy.py" ] || {
    echo "missing tools/deploy.py in --resources; stage resources with desktop/packaging/common/stage_resources.py" >&2
    exit 1
}
[ -n "$OUT" ] || usage
[ -n "$APPIMAGETOOL" ] && [ -f "$APPIMAGETOOL" ] || { echo "missing --appimagetool" >&2; exit 1; }
[ -x "$APPIMAGETOOL" ] || chmod 755 "$APPIMAGETOOL" 2>/dev/null || {
    echo "appimagetool is not executable: $APPIMAGETOOL" >&2
    exit 1
}

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$HERE/../../.." && pwd)
VERSION=$(tr -d '\r\n' < "$REPO_ROOT/VERSION")
case "$VERSION" in
    ""|*[!0-9A-Za-z.-]*)
        echo "invalid VERSION for artifact naming: $VERSION" >&2
        exit 1
        ;;
esac
mkdir -p "$OUT"
OUT=$(CDPATH= cd -- "$OUT" && pwd)
APPDIR="$OUT/NactopusInstaller.AppDir"
rm -rf "$APPDIR"
mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/lib/nactopus" "$APPDIR/usr/share/applications" \
         "$APPDIR/usr/share/icons/hicolor/256x256/apps" "$APPDIR/usr/lib/nactopus/repo"

cp "$BINARY" "$APPDIR/usr/bin/nactopus-installer"
chmod 755 "$APPDIR/usr/bin/nactopus-installer"
cp "$HELPER" "$APPDIR/usr/lib/nactopus/nactopus-helper"
chmod 755 "$APPDIR/usr/lib/nactopus/nactopus-helper"
cp -R "$RESOURCES/." "$APPDIR/usr/lib/nactopus/repo/"
cp "$HERE/nactopus-installer.desktop" "$APPDIR/nactopus-installer.desktop"
cp "$HERE/nactopus-installer.desktop" "$APPDIR/usr/share/applications/nactopus-installer.desktop"
# Keep X-AppImage-Version in sync with the repository VERSION file so the
# AppImage metadata never drifts from the artifact name. Write through a
# temporary file for portability across sed implementations.
for entry in "$APPDIR/nactopus-installer.desktop" "$APPDIR/usr/share/applications/nactopus-installer.desktop"; do
    sed "s/^X-AppImage-Version=.*/X-AppImage-Version=$VERSION/" "$entry" > "$entry.tmp"
    mv "$entry.tmp" "$entry"
done
cp "$REPO_ROOT/ui/assets/nactopus-logo.png" "$APPDIR/nactopus-installer.png"
cp "$REPO_ROOT/ui/assets/nactopus-logo.png" "$APPDIR/usr/share/icons/hicolor/256x256/apps/nactopus-installer.png"
cp "$HERE/AppRun" "$APPDIR/AppRun"
chmod 755 "$APPDIR/AppRun"
ln -sf nactopus-installer.png "$APPDIR/.DirIcon"

# Refuse private keys or symlinks in resources; prune Python caches.
find "$APPDIR/usr/lib/nactopus/repo" -type f -name '*.pyc' -delete
if find "$APPDIR/usr/lib/nactopus/repo" -type l | grep -q .; then
    echo "refusing symlink in AppDir resources" >&2; exit 1
fi
if grep -RIl -- '-----BEGIN.*PRIVATE KEY-----' "$APPDIR/usr/lib/nactopus/repo" 2>/dev/null | grep -q .; then
    echo "refusing private key material in AppDir resources" >&2; exit 1
fi

# Bundle non-glibc private libraries, excluding the C runtime and host GPU
# drivers. X11/system integration libraries are staged for a consistent baseline.
copy_libs() {
    target=$1
    ldd "$target" 2>/dev/null | awk '{for (i=1;i<=NF;i++) if ($i=="=>") {print $(i+1); break}}' | while IFS= read -r lib; do
        case "$lib" in
            ""|"not")
                echo "missing shared library dependency for $target" >&2
                exit 1
                ;;
            /*) ;;
            *) continue ;;
        esac
        base=$(basename "$lib")
        case "$base" in
            libc.so.*|libm.so.*|libdl.so.*|libpthread.so.*|librt.so.*|libresolv.so.*|ld-linux*|linux-vdso*|libgcc_s.so.*|\
            libGL.so.*|libEGL.so.*|libGLX.so.*|libGLdispatch.so.*|libvulkan.so.*|libdrm.so.*|libgbm.so.*|libcuda.so.*|libnvidia*)
                continue ;;
        esac
        if [ ! -f "$APPDIR/usr/lib/$base" ]; then
            cp -L "$lib" "$APPDIR/usr/lib/$base"
            chmod 644 "$APPDIR/usr/lib/$base"
        fi
    done
}
copy_libs "$APPDIR/usr/bin/nactopus-installer"
copy_libs "$APPDIR/usr/lib/nactopus/nactopus-helper"
# Copy transitive dependencies of bundled libraries once more (bounded loop).
for round in 1 2 3; do
    for lib in "$APPDIR/usr/lib"/*.so*; do
        [ -f "$lib" ] || continue
        copy_libs "$lib"
    done
done

# Never emit an AppDir with unresolved ELF dependencies. This checks both
# executables and every bundled private library against the staged lib directory.
check_libs() {
    target=$1
    missing=$(LD_LIBRARY_PATH="$APPDIR/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
        ldd "$target" 2>/dev/null | awk '/=> not found/ {print $1}')
    if [ -n "$missing" ]; then
        echo "unresolved shared libraries for $target: $missing" >&2
        exit 1
    fi
}
check_libs "$APPDIR/usr/bin/nactopus-installer"
check_libs "$APPDIR/usr/lib/nactopus/nactopus-helper"
for lib in "$APPDIR/usr/lib"/*.so*; do
    [ -f "$lib" ] || continue
    check_libs "$lib"
done

if [ -z "$SIGN_KEY" ]; then
    echo "WARNING: building an unsigned Linux AppImage (local/fixture build only; not distributable)" >&2
fi
export ARCH=x86_64
IMAGE="$OUT/Nactopus-Installer-${VERSION}-Linux-x86_64.AppImage"
IMAGE_NAME=$(basename "$IMAGE")
rm -f "$IMAGE"
# Some appimagetool builds require FUSE; fall back to extract-and-run for
# both signed and unsigned invocations.
run_appimagetool() {
    "$APPIMAGETOOL" "$@" "$APPDIR" "$IMAGE" || \
        "$APPIMAGETOOL" --appimage-extract-and-run "$@" "$APPDIR" "$IMAGE"
}
if [ -n "$SIGN_KEY" ]; then
    run_appimagetool --sign --sign-key "$SIGN_KEY" --no-appstream
else
    run_appimagetool --no-appstream
fi
chmod 755 "$IMAGE"
# Detached signature if a signing key is configured.
if [ -n "$SIGN_KEY" ]; then
    gpg --batch --yes --armor --detach-sign --local-user "$SIGN_KEY" -o "$IMAGE.asc" "$IMAGE"
fi
( cd "$OUT" && sha256sum "$IMAGE_NAME" > SHA256SUMS )
printf 'Verify: sha256sum -c SHA256SUMS\nexecute: chmod +x %s && ./%s\nIf FUSE is unavailable: ./%s --appimage-extract && ./squashfs-root/AppRun\n' \
    "$IMAGE_NAME" "$IMAGE_NAME" "$IMAGE_NAME" > "$OUT/VERIFY.txt"
echo "Linux artifacts in $OUT"
ls -l "$IMAGE"
