#!/bin/bash
# Publishes main's files to the public GitHub mirror (remote "github") as one commit per release, on a local
# branch "public". The mirror gets each release's complete source, not the private development history.
# Run it before each App Store release; the app's Settings › About › Licences links to the mirror.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

version=$(sed -n 's/^MARKETING_VERSION = //p' apps/Config/Shared.xcconfig)
build=$(sed -n 's/^CURRENT_PROJECT_VERSION = //p' apps/Config/Shared.xcconfig)
tree=$(git rev-parse 'main^{tree}')
message="TSE-S IPTV $version ($build)"

parent=""
if git rev-parse -q --verify refs/heads/public >/dev/null; then
    if [ "$(git rev-parse 'public^{tree}')" = "$tree" ]; then
        echo "The public branch already matches main."
    else
        parent="-p public"
    fi
fi
if [ -n "$parent" ] || ! git rev-parse -q --verify refs/heads/public >/dev/null; then
    commit=$(git commit-tree "$tree" $parent -m "$message")
    git update-ref refs/heads/public "$commit"
    echo "public: $message ($commit)"
fi
git push github public:main
