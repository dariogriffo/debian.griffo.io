REPO=lowfi-debian
PACKAGE_VERSION=$1
BUILD_VERSION=${2:-1}
PACKAGE_NAME=lowfi
# Upstream publishes a Linux binary for x86_64 only.
ARCHITECTURES="amd64"
find deb/ -mindepth 2 -type f -name "*${PACKAGE_NAME}*" -delete

./download_stable_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}
./download_stable_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}

# lowfi-mpris: the same release, compiled here with MPRIS (upstream's binary
# has it off). Built on Debian 12, glibc 2.34, so it goes into every suite,
# bookworm and jammy included. Conflicts with lowfi: users install one.
./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} lowfi-mpris ${ARCHITECTURES}
./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} lowfi-mpris ${ARCHITECTURES}

cd ${PWD}

find src/ -type f -name "*${PACKAGE_NAME}*" -delete 2>/dev/null || true
./download_src_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME}
