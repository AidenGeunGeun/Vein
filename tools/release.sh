#!/bin/zsh
# tools/release.sh          builds and checks the last commit in build/release. Submits to Apple with a Developer ID, not to GitHub.
# tools/release.sh draft    puts that onto GitHub as a draft, and makes it first where it is not there.
# tools/release.sh publish  sends the draft to people: every Vein finds it within a day, and Homebrew installs it.
#
# It needs a Developer ID Application, its login for the notary service under the name "vein" (`xcrun notarytool store-credentials vein`), and
# Sparkle's private key in the keychain (`build/sparkle/bin/generate_keys` makes it, once). Or name them: IDENTITY, and KEY, a file with the
# private key. An IDENTITY of another kind only tries this script: nothing is notarized or uploaded.
set -e
setopt pipefail
ROOT=${0:A:h:h}; OUT=$ROOT/build/release; REPOSITORY=AidenGeunGeun/Vein
CASK=repos/AidenGeunGeun/homebrew-tap/contents/Casks/vein.rb
KEY=${KEY:+${KEY:A}}
stop() { echo "$1" >&2; exit 1; }
# Through a pipe, because macOS asks for the password every time that one of Sparkle's own programs reads the key.
key() { if [[ -n $KEY ]]; then cat $KEY; else security find-generic-password -s https://sparkle-project.org -a ed25519 -w; fi }
[[ $# == 0 || $1 == (draft|publish) ]] || stop "usage: tools/release.sh [draft|publish]"
COMMIT=$(git -C $ROOT rev-parse HEAD)
NOTES='Download **Vein.dmg** and drag Vein to Applications. It needs a Mac with Apple silicon and macOS 26 or newer. An installed Vein updates itself, and `appcast.xml` is only for that.'
VERSION=$(git -C $ROOT show HEAD:app/Info.plist | plutil -extract CFBundleShortVersionString raw -)
[[ $# == 0 || $(git -C $ROOT ls-remote origin refs/heads/main | cut -f1) == $COMMIT ]] || stop "The last commit is not main on GitHub."

if [[ $1 == publish ]]; then
  sum=$(gh release view v$VERSION -R $REPOSITORY --json assets -q '.assets[] | select(.name == "Vein.dmg").digest')
  [[ $sum == sha256:* ]] || stop "The release $VERSION has no Vein.dmg."
  gh release edit v$VERSION -R $REPOSITORY --draft=false --latest
  cask=$(gh api $CASK -q .content | base64 -d | sed "s/^  version .*/  version \"$VERSION\"/; s/^  sha256 .*/  sha256 \"${sum#sha256:}\"/")
  gh api -X PUT $CASK -f message="Vein $VERSION" -f sha=$(gh api $CASK -q .sha) -f content="$(base64 <<< $cask)" -q .commit.html_url
  exit 0
fi

make_it() {
  local identity=${IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)} team=
  [[ -n $identity ]] || stop "There is no Developer ID Application in the keychain."
  [[ $identity == "Developer ID Application: "* ]] && team=${${identity##*\(}%\)}
  WORK=$(mktemp -d); trap 'rm -rf $WORK' EXIT
  # Not through a pipe: tar can close it before git is done, and that would end this script without a word.
  git -C $ROOT archive -o $WORK/source.tar $COMMIT; tar -xf $WORK/source.tar -C $WORK; rm $WORK/source.tar
  cd $WORK
  [[ -n $(plutil -extract SUPublicEDKey raw app/Updates.plist) ]] || stop "SUPublicEDKey in app/Updates.plist is empty: Vein could not tell its own updates from others."

  echo "Building Vein $VERSION"
  make -j${CORES:-8} dmg UPDATES=app/Updates.plist IDENTITY="$identity" > make.log 2>&1 || { tail -20 make.log; exit 1; }
  codesign --verify --deep --strict build/Vein.app
  codesign --sign "$identity" build/Vein.dmg
  if [[ -n $team ]]; then
    # macOS loads Sparkle into Vein only where both have one team.
    for code in build/Vein.app build/Vein.app/Contents/Frameworks/Sparkle.framework; do
      codesign -dv $code 2>&1 | grep -qx "TeamIdentifier=$team" || stop "$code is not signed by $team."
    done
    xcrun notarytool submit build/Vein.dmg --keychain-profile vein --wait --no-progress | tee notary.log
    grep -q "status: Accepted" notary.log || stop "Apple has not accepted it. Why: xcrun notarytool log ID --keychain-profile vein"
    xcrun stapler staple build/Vein.dmg
    spctl --assess --type open --context context:primary-signature --verbose build/Vein.dmg
  fi

  # The feed names this one version, and is signed as the image is.
  mkdir feed; cp build/Vein.dmg feed/
  key | build/sparkle/bin/generate_appcast --ed-key-file - --maximum-deltas 0 --download-url-prefix https://github.com/$REPOSITORY/releases/download/v$VERSION/ \
    -o feed/appcast.xml feed | tee feed.log
  ! grep -q Warning feed.log || stop "The key does not fit SUPublicEDKey in app/Updates.plist."
  key | build/sparkle/bin/sign_update --ed-key-file - --verify feed/appcast.xml
  key | build/sparkle/bin/sign_update --ed-key-file - --verify feed/Vein.dmg "$(sed -n 's/.*edSignature="\([^"]*\)".*/\1/p' feed/appcast.xml)"
  for part in "<sparkle:shortVersionString>$VERSION<" "/download/v$VERSION/Vein.dmg\"" "<sparkle:bundleIdentifier>"; do
    grep -q -- "$part" feed/appcast.xml || stop "The feed has no $part"
  done
  rm -rf $OUT; mkdir -p $OUT; mv feed/* $OUT/
  # Only what is notarized may be uploaded, and only as it is now.
  [[ -z $team ]] || (cd $OUT; shasum -a 256 Vein.dmg appcast.xml > checked; echo $COMMIT > commit)
  echo "$OUT has Vein $VERSION and its feed."
}

if [[ $1 == draft ]]; then
  ! gh release view v$VERSION -R $REPOSITORY > /dev/null 2>&1 || stop "There is a release $VERSION already. Raise CFBundleShortVersionString in app/Info.plist."
fi
made() { [[ $(cat $OUT/commit 2> /dev/null) == $COMMIT ]] && (cd $OUT && shasum -a 256 -c checked > /dev/null) }
if [[ $1 != draft ]] || ! made; then make_it; fi
draft=(gh release create v$VERSION -R $REPOSITORY --draft --target $COMMIT --title "Vein $VERSION" --notes "$NOTES" $OUT/Vein.dmg $OUT/appcast.xml)
[[ $1 == draft ]] || { echo "The draft is made with: ${(j: :)${(@q-)draft}}"; exit 0 }
made || stop "It is not notarized."
"${draft[@]}"
echo "Look at the draft, then run tools/release.sh publish. Both files stay in it: every Vein looks into the latest release for appcast.xml."
