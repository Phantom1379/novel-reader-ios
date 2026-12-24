# Novel Reader (iOS)

Reads Chinese web novels from three sources (八八书吧 88shuba.com, UU看书 uukanshu.cc, 努努书坊 kanunu8.com) and translates chapters to English on demand, on device.

- Originals stay on the source sites; a chapter is only fetched when you open it.
- Translation engines: Gemini API (paste a free key in Settings; free tier is plenty) or a fully on-device GGUF model (Qwen 2.5 3B reads Chinese best; downloaded inside the app).
- Library bookmarks novels and remembers your reading position.
- Duo-ready: single pane on the cover screen, two-pane catalogue/reader on the inner display.

Build: GitHub Actions builds an unsigned IPA on every push (same pipeline as Pocket Chat); download it from the run's artifacts or Releases and sign it the usual way.
