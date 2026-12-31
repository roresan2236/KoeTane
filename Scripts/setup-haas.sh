#!/bin/zsh
emulate -LR zsh
set -euo pipefail
umask 077
standard='https://huggingface.co/third-intelligence/Haas-ja-v1.5-CoreML/resolve/d94a9ea278fe0b23d2e4fcc3c4d5e11d547ee061'
whisper='https://huggingface.co/jojonki/Haas-ja-v1.5-jojonki-ONNX/resolve/292ff005343bd18a173a7cd096f9b5c587d6e30f'
parent=${1:-"${0:A:h:h}/build/haas-model"}
list=${0:A:h}/haas-int8.sha256
mkdir -p -- "$parent"
cd -- "$parent"
install_model() {
    local folder=$1 base=$2
    if [[ -e "$folder" || -L "$folder" ]]; then
        /usr/bin/grep -F "  $folder/" "$list" | /usr/bin/shasum -a 256 -c -
        return
    fi
    stage=$(/usr/bin/mktemp -d "$PWD/.haas-download.XXXXXXXX")
    while read -r digest file; do
        [[ "$file" == "$folder/"* && "$file" != *..* ]] || continue
        remote=$file
        if [[ "$file" == "$folder/NOTICE" ]]; then remote=NOTICE; fi
        dst="$stage/$file"
        /bin/mkdir -p "${dst:h}"
        /usr/bin/curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
            --retry 2 --max-time 1800 --connect-timeout 20 "$base/$remote" --output "$dst"
        result=$(/usr/bin/shasum -a 256 < "$dst")
        [[ ${result%% *} == "$digest" ]] || { print -u2 "SHA256 mismatch: $file"; exit 1; }
    done < "$list"
    [[ $(/usr/bin/find "$stage/$folder" -type f | /usr/bin/wc -l) -eq "$3" ]]
    [[ ! -e "$folder" && ! -L "$folder" ]]
    /bin/mv "$stage/$folder" "$folder"
    /bin/rmdir "$stage"
}

install_model Haas-ja-v1.5-int8 "$standard" 9
install_model Haas-ja-v1.5-jojonki-int8 "$whisper" 3
