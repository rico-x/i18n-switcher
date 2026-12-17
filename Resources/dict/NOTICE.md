# Dictionary data

`en.i18nd` and `ru.i18nd` are built by `swift run -c release i18n-dict` from:

- the word frequency lists `en_50k.txt` and `ru_full.txt` (its first 200 000 words) of
  [FrequencyWords](https://github.com/hermitdave/FrequencyWords) by Hermit Dave, built from
  OpenSubtitles 2018 subtitles and licensed under
  [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/);
- the curated word lists in `Sources/I18NCore/BuiltinWords.swift` and `data/extra/`.

The files hold hashes of the words and of their beginnings and character trigram counts. They are
adapted from the frequency lists (filtered and hashed) and are licensed under
[CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). The rest of the repository is
under the MIT License (`LICENSE`).
