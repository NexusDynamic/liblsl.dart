# Release settings

Read by the release workflows when a `peer_chat-v<version>` tag is pushed
(see `.github/workflows/release.yml` and `build-app.yml`):

- `pages-path`: where the web build goes on GitHub Pages, instead of the
  app's name. `chat`, so the hosted copy stays at
  <https://nexusdynamic.org/liblsl.dart/chat/> and invite links already sent
  keep working.
- `web-defines.json`: passed to the web build as `--dart-define-from-file`.
  The hosted copy is serverless only: a page on GitHub Pages has no hub to
  point anyone at. The desktop and Android builds keep every mode.
