REPO=copyq-debian
PACKAGE_VERSION=$1
BUILD_VERSION=${2:-1}
PACKAGE_NAME=copyq
PWD=$(pwd)

# One source package builds Debian's three binaries: copyq, copyq-plugins
# (same version only) and copyq-doc (Architecture: all). Built once in trixie
# against Qt 6.8 + KDE Frameworks 6, so bookworm, jammy and noble (Qt 6.2/6.4,
# no KF6) keep their archive copyq. Narrow patterns: copyq is a prefix of the
# other two.
export EXCLUDE="bookworm:amd64 bookworm:arm64 bookworm:all jammy:amd64 jammy:arm64 jammy:all noble:amd64 noble:arm64 noble:all"
find deb/ -mindepth 2 \( -type f -o -type l \) \( -name "copyq_*" -o -name "copyq-plugins_*" -o -name "copyq-doc_*" \) -delete

for BINARY in copyq copyq-plugins
do
  ./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${BINARY} amd64,arm64
  cd ${PWD}
  ./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${BINARY} amd64,arm64
  cd ${PWD}
done
./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} copyq-doc all
cd ${PWD}
./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} copyq-doc all
cd ${PWD}

find src/ -type f -name "${PACKAGE_NAME}_*" -delete 2>/dev/null || true
./download_src_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME}
