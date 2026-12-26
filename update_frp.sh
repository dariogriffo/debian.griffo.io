REPO=frp-debian
PACKAGE_VERSION=$1
BUILD_VERSION=${2:-1}
PACKAGE_NAME=frp

find deb/ -mindepth 2 -type f -name "${PACKAGE_NAME}_*" -delete

# Static Go binaries. bookworm has no riscv64/loong64; Ubuntu has no armel/loong64.
export EXCLUDE="bookworm:riscv64 bookworm:loong64"
ARCHITECTURES="amd64,arm64,armel,armhf,loong64,riscv64"
./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}

cd ${PWD}

ARCHITECTURES="amd64,arm64,armhf,riscv64"
./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}

cd ${PWD}

find src/ -type f -name "${PACKAGE_NAME}_*" -delete 2>/dev/null || true
./download_src_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME}
