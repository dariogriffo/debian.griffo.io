REPO=rustdesk-debian
PACKAGE_VERSION=$1
BUILD_VERSION=${2:-1}
PACKAGE_NAME=rustdesk
ARCHITECTURES="amd64,arm64,riscv64"
# riscv64 needs glibc 2.38 and libsodium23 (forky, sid and stonking moved to libsodium26).
export EXCLUDE="bookworm:riscv64 jammy:riscv64 forky:riscv64 sid:riscv64 stonking:riscv64"

find deb/ -mindepth 2 -type f -name "${PACKAGE_NAME}_*" -delete

./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}
./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}

cd ${PWD}

find src/ -type f -name "${PACKAGE_NAME}_*" -delete 2>/dev/null || true
./download_src_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME}
