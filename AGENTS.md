# Deslopify agent notes

- Build the app: `./scripts/build-app.sh` → `dist/Deslopify.app`, signed with the first "Apple Development" identity so the Accessibility grant persists.
- Debug run with logs: `dist/Deslopify.app/Contents/MacOS/Deslopify --log`. It prints one line per change: app, phrase count, passage result, and AX rects per phrase. When launched from a terminal, it inherits the terminal's Accessibility trust.
- Phrase parity: the `deslop` CLI must reproduce Slop Sans exactly. Compare its bracketed output with `eval/contract.txt`, `eval/context.txt`, and the `rendered` fields of `eval/SlopSans-{blind,validation,final,release,unseen,extra}.json` from a slopsans checkout. The last check was 1192/1192.
- Passage score parity: shape `" " + clean(text) + " "` with `dist/SlopSans.ttf` through uharfbuzz with `ss03` on and off (calt and kern off). The width difference must equal `deslop --score`.
- Data in `Sources/DeslopCore/Resources` is copied from slopsans `source/`. Keep NOTICE.md and EcoGPT-LICENSE.txt with it.
- Live UI checks steal focus. Ask the user before driving their apps.
