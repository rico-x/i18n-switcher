#!/bin/bash
# Downloads the data the developer tools need into data/raw (not part of the repository):
#   data/raw/frequencywords/{en,ru}_50k.txt  word frequency lists for i18n-dict (CC BY-SA 4.0,
#                                            see Resources/dict/NOTICE.md)
#   data/raw/leipzig/*/                      news and web sentences for i18n-eval (evaluation only)
# The app itself needs none of it: the built dictionaries are in Resources/dict.
set -euo pipefail
cd "$(dirname "$0")/.."

FREQUENCY=https://raw.githubusercontent.com/hermitdave/FrequencyWords/master/content/2018
CORPORA=https://downloads.wortschatz-leipzig.de/corpora

mkdir -p data/raw/frequencywords data/raw/leipzig
for language in en ru; do
    file=data/raw/frequencywords/${language}_50k.txt
    [[ -s $file ]] || curl -fsSL "$FREQUENCY/$language/${language}_50k.txt" -o "$file"
    echo "$file"
done
for corpus in eng_news_2023_10K rus_news_2023_10K eng-com_web-public_2018_10K rus-ru_web-public_2019_10K; do
    directory=data/raw/leipzig/$corpus
    if [[ ! -d $directory/$corpus ]]; then
        mkdir -p "$directory"
        curl -fsSL "$CORPORA/$corpus.tar.gz" -o "$directory/$corpus.tar.gz"
        tar -xzf "$directory/$corpus.tar.gz" -C "$directory"
    fi
    echo "$directory"
done
