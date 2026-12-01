# Mangaki localization glossary

The tone reference is the Russian translation: short and friendly, addressing the user the way iOS system apps do in that language, the vocabulary manga readers use. Strings are UI text: keep them about as long as the English, never longer than needed.

`scripts/l10n.py` reads the "Never translate" section below: a translation that equals the English source fails validation unless everything left after removing these terms and format specifiers is punctuation.

## Never translate

Brand, product and format names stay exactly as written:

`Mangaki` `tanaki` `Komga` `CBZ` `EPUB` `PDF` `ZIP` `MIT` `GRDB.swift` `Nuke` `ZIPFoundation` `HTTPS` `HTTP` `URL` `REST API` `API` `JS` `Wi-Fi` `OK` `iOS` `iPhone` `iPad`

iOS app and setting names (Files, Settings, Safari) take the name Apple uses in that language, for example Files → Fichiers (fr), Dateien (de), ファイル (ja).

## Fixed translations

Use exactly these words for these concepts. "title" means one manga series in the library, not a heading.

| English | es | pt-BR | fr | de | it | id | vi | tr | pl | uk | ja | ru (reference) |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| manga | manga | mangá | manga | Manga | manga | manga | manga | manga | manga | манґа | マンガ | манга |
| manhwa | manhwa | manhwa | manhwa | Manhwa | manhwa | manhwa | manhwa | manhwa | manhwa | манхва | 韓国マンガ | манхва |
| manhua | manhua | manhua | manhua | Manhua | manhua | manhua | manhua | manhua | manhua | маньхуа | 中国マンガ | маньхуа |
| webtoon | webtoon | webtoon | webtoon | Webtoon | webtoon | webtoon | webtoon | webtoon | webtoon | вебтун | 縦読みマンガ | вебтун |
| novel (light novel) | novela | novel | roman | Novel | romanzo | novel | tiểu thuyết | roman | powieść | новела | 小説 | ранобэ |
| chapter | capítulo | capítulo | chapitre | Kapitel | capitolo | chapter | chương | bölüm | rozdział | розділ | 話 | глава |
| Ch. (abbreviation) | Cap. | Cap. | Ch. | Kap. | Cap. | Ch. | Ch. | Böl. | Rozdz. | Розд. | 第…話 | Гл. |
| title (a series) | título | título | titre | Titel | titolo | judul | truyện | seri | tytuł | тайтл | 作品 | тайтл |
| library | biblioteca | biblioteca | bibliothèque | Bibliothek | libreria | pustaka | thư viện | kitaplık | biblioteka | бібліотека | ライブラリ | библиотека |
| source | fuente | fonte | source | Quelle | fonte | sumber | nguồn | kaynak | źródło | джерело | ソース | источник |
| reader (the reading screen) | lector | leitor | lecteur | Reader | lettore | pembaca | trình đọc | okuyucu | czytnik | читалка | リーダー | читалка |
| download (verb) | descargar | baixar | télécharger | herunterladen | scaricare | unduh | tải xuống | indir | pobierz | завантажити | ダウンロード | скачать |
| downloads (noun) | descargas | downloads | téléchargements | Downloads | download | unduhan | tải xuống | indirilenler | pobrane | завантаження | ダウンロード | загрузки |
| read (state) | leído | lido | lu | gelesen | letto | sudah dibaca | đã đọc | okundu | przeczytane | прочитано | 既読 | прочитано |
| unread | no leído | não lido | non lu | ungelesen | non letto | belum dibaca | chưa đọc | okunmadı | nieprzeczytane | непрочитане | 未読 | не прочитано |
| Browse (tab) | Explorar | Explorar | Explorer | Entdecken | Esplora | Jelajahi | Khám phá | Keşfet | Przeglądaj | Каталог | 探す | Каталог |
| Updates (tab) | Novedades | Novidades | Nouveautés | Neu | Novità | Pembaruan | Cập nhật | Yenilikler | Nowości | Оновлення | 更新 | Обновления |
| personal server | servidor personal | servidor pessoal | serveur personnel | eigener Server | server personale | server pribadi | máy chủ riêng | kişisel sunucu | własny serwer | власний сервер | 個人サーバー | личный сервер |

## Language notes

- es: one neutral Latin American Spanish for es-MX and es-ES. Use "tú", avoid regional slang and "vosotros".
- pt-BR: Brazilian Portuguese, "você".
- fr: "vous", as iOS does. Put a non-breaking space before `:`, `?`, `!` and `%`.
- de: "du", the way current iOS German does.
- it: "tu".
- id: informal-polite ("kamu" is fine, avoid "Anda" stiffness where a shorter form works).
- vi: neutral, no "bạn" unless needed.
- tr: "sen" form for actions is fine in UI buttons (imperative).
- pl: address the user as iOS does; uk: "ви", like the Russian reference. Both: follow the plural categories carefully (one, few, many, other).
- ja: plain polite UI style (です/ます only in full sentences; labels and buttons are nouns or short verbs).
