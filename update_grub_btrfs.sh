REPO=grub-btrfs-debian
PACKAGE_VERSION=$1
BUILD_VERSION=${2:-1}
PACKAGE_NAME=grub-btrfs
PWD=$(pwd)
find deb/ -mindepth 2 -type f -name "${PACKAGE_NAME}_*" -delete

# grub-btrfs is plain shell scripts, so a single Architecture: all
# package serves every architecture; reprepro fans it into each arch index.
ARCHITECTURES="all"
./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}

cd ${PWD}

./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}

cd ${PWD}

find src/ -type f -name "${PACKAGE_NAME}_*" -delete 2>/dev/null || true
./download_src_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME}
