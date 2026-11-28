# Overdracht — Otium-werk aan HongMix (28-11-2026)

Stand van het eigen werk (fork `otiumvisuals/HongMix`), zodat je op een andere computer verder kunt.

## Stand upstream

HongMix 2.4.3 bevat al: Video Cue (PR #15), MultiLayouts (PR #16) en de Input Settings-preview (PR #17), plus eerdere PR's #9–#14. Fork-`main` staat gelijk aan upstream 2.4.3. De oude branches `otium/video-cue`, `otium/multilayouts`, `otium/settings-preview` e.a. zijn gemerged en niet meer nodig.

## Branches (allemaal op upstream 2.4.3)

| Branch | Wat | Status |
|---|---|---|
| `otium/local-all` | **Werkversie** = 2.4.3 + data sources + tally-titelbalk + Swift 6.2-testfix + deze notitie | alleen fork, geen PR |
| `otium/data-sources` | Data sources: Excel, JSON, XML/RSS, tekst; koppelingen tekst/afbeelding/kleur/zichtbaarheid/tabel; rij-offset en vaste rij; titelveld **Tabel**; templates "Data table" en "Next up"; `SetTablePage`; uitgebreide `DataSourceBind`; snapshot-hooks `datasources` / `titleeditor` | klaar voor PR |
| `otium/tally-header` | Black & White-skin: tallykleur alleen in de titelbalk van Preview/Program (getint, Program sterker dan Preview, hardware-glans, kleurlijn), rand rustig grijs, **standaard aan**; 8 pt extra ruimte rond de transitiekolom | klaar voor PR |

Beide PR-branches raken `Resources/en.json` aan het eind van het bestand: wie als tweede gemerged wordt krijgt daar een (triviaal) conflict.

Voorkeur gebruiker: nergens naar "Mitti" verwijzen (code, docs, PR-teksten).

## Bouwen op een nieuwe Mac

```bash
git clone https://github.com/otiumvisuals/HongMix.git && cd HongMix
git remote add upstream https://github.com/HongMix/HongMix.git
git switch otium/local-all
brew install srt dav1d opus libvpx openssl@3 pkgconf ffmpeg cmake
bash scripts/fetch-cef.sh          # ingebouwde browser (browser-inputs)
bash scripts/build-cli.sh          # → build/cli/HongMix.app
bash scripts/test-core.sh
bash tests/datasources/run.sh && bash tests/videocue/run.sh && bash tests/multilayout/run.sh
```

Optioneel, niet in git (licentie): NDI SDK for Apple (installeren in `/Library/NDI SDK for Apple`) en de Blackmagic DeckLink SDK (headers uit `Mac/include/` naar `ThirdParty/DeckLinkSDK/include/`).

Swift 6.2 (Xcode 26) geeft soms "unable to type-check this expression in reasonable time" bij lange rekenexpressies: opsplitsen in tussenvariabelen met expliciet type (zo opgelost in Replay, PlacementEditor en de MultiLayout-test).

Sinds 2.4.3 gebruikt de app Swift Observation: views krijgen de engine met `@Environment(SwitcherEngine.self) var engine` en `.environment(engine)` (niet meer `@EnvironmentObject` / `.environmentObject`).

## Testen in de app

De HTTP-API (poort 8088) staat standaard uit: Settings › Network › Remote control. Handig: `SnapshotInput`, `SnapshotWindow` en `SnapshotView Value=datasources,<pad>` / `titleeditor:<input>,<pad>` voor beelden zonder scherm.

## Volgende stap: gasten inbellen via VDO.Ninja

Gewenst: videocalls vanuit HongMix met green room, moderators met webcam, berichten, en per spreker zichtbaar "ready / not ready" voor talk/program. Idee: HongMix maakt room-/gast-/director-links, elke live gast wordt een schone browser-input (CEF rendert video + audio al), regie via de VDO.Ninja remote-API (`&api=`) of de SDK (`@vdoninja/sdk`). Nog te doen: onderzoek naar primaire bronnen vastleggen in `docs/research/vdo-ninja.md` (eerdere poging afgebroken door slaapstand), daarna ontwerp + tdd. Bronnen:
- https://docs.vdo.ninja/advanced-settings/api-and-midi-parameters/api/api-reference
- https://sdk.vdo.ninja/docs/guides.html
- https://github.com/steveseguin/vdo.ninja
