#!/usr/bin/env bash
mkdir -p "${HOME}/bin"
curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o "${HOME}/bin/repo"
chmod a+rx "${HOME}/bin/repo"
echo "${HOME}/bin" >> "$GITHUB_PATH"
