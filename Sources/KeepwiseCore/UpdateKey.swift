/// Public half of the key that signs updates. `scripts/setup-updates.sh` fills it in; the private half is only in the
/// maintainer's Keychain and the repository's Actions secrets. While this is empty, Keepwise still says when there is a
/// newer version, but leaves the download to you: it never installs something it cannot verify.
package enum UpdateKey {
    package static let trusted: [String] = ["biM+bInkf4NV76o7ThL6vx8BBbg2q1VeX/gv6pNnSIs="]
}
