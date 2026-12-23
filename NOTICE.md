# Notices

## Slop Sans phrase rules

`Sources/DeslopCore/Resources/{phrases,cues,mined,training}.txt` and the cue and template rules in
`Highlighter.swift` come from [Slop Sans](https://github.com/context-dot-dev/slopsans) by
[Context.dev](https://context.dev). Deslopify reproduces the font's `calt` matching in Swift instead of shipping the font.

## Passage scorer — powered by EcoGPT

`Sources/DeslopCore/Resources/rank.json` is the Slop Sans document scorer, distilled from
[DualDet-v3-9B](https://huggingface.co/ecogpt/dualdet-v3-9b) by [EcoGPT](https://ecogpt.com).
Its use is subject to the [EcoGPT Attribution License](EcoGPT-LICENSE.txt), which requires this credit.

## Humanizer rewrite skill

`Sources/DeslopCore/Resources/Humanizer.md` comes from [blader/humanizer](https://github.com/blader/humanizer)
by Siqi Chen, licensed under the [MIT License](Humanizer-LICENSE.txt).

A flag is a style cue, never proof of authorship.
