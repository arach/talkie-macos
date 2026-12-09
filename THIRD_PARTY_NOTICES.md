# Third-party notices

The root [PolyForm Noncommercial License 1.0.0](LICENSE) applies to Talkie's own code. It does not
replace the licenses of dependencies, bundled fonts, vendored code, or other
third-party material. Preserve the applicable notices when copying or
redistributing those components.

This file inventories directly bundled components and known dependency
boundaries. It is not a complete bill of materials for a compiled application.
Before distributing an app, npm package, or website bundle, collect the notices
for its exact resolved dependencies and include them in that distribution.
Keeping notices in this repository does not establish that a build includes them.

## Vendored JavaScript

| Component | Bundled file | License and retained text |
| --- | --- | --- |
| Marked 12.0.2 | `apps/macos/TalkieKit/Sources/TalkieKit/Resources/MarkdownStudio/vendor/marked.min.js` | [Upstream license](https://github.com/markedjs/marked/blob/v12.0.2/LICENSE.md); [retained text](docs/legal/third-party/marked-12.0.2-LICENSE.md), including the MIT and Markdown notices |
| xterm.js 5.5.0 | `apps/macos/Talkie/Resources/AgentConsole/` | [Retained MIT license](docs/legal/third-party/xterm-LICENSE.txt), from [upstream 5.5.0](https://github.com/xtermjs/xterm.js/blob/5.5.0/LICENSE) |
| xterm fit addon | Same terminal resource directories | [Retained MIT license](docs/legal/third-party/xterm-addon-fit-LICENSE.txt). The bundled code matches public releases 0.8.0, 0.9.0, and 0.10.0; the original version is not uniquely identifiable. All three have the same license. |

The minified files alone do not contain the full permission notices. The linked
texts must accompany copies distributed outside this repository.

## Optional Granite speech runtime

The Granite provider uses transcribe.cpp v0.4.1 at revision
`4d7c1ccefd39e5a9ea36cca5f8fefc6dcc14b99b`. Its C header is retained in
`apps/macos/TalkieEngineCore/Sources/TalkieGraniteC/vendor/`. The optional native
bundle also includes ggml from that checkout. Both use MIT licenses:
[transcribe.cpp notice](apps/macos/TalkieEngineCore/Sources/TalkieGraniteC/vendor/LICENSE-transcribe.txt)
and [ggml notice](apps/macos/TalkieEngineCore/Sources/TalkieGraniteC/vendor/LICENSE-ggml.txt).
The runtime packaging script places both notices in the app's
`Contents/Resources/GraniteRuntime/` directory. Model weights are imported
separately and are not included in the app bundle or repository.

## Bundled fonts

These fonts retain the SIL Open Font License 1.1 and their original notices.
The font versions below come from the bundled files' name tables.

| Font | Locations | License text |
| --- | --- | --- |
| Cormorant Garamond 4.003 | `apps/macos/Talkie/Resources/Fonts/`, `apps/macos/TalkieKit/Sources/TalkieKit/Resources/Fonts/` | [Retained OFL](docs/legal/third-party/Cormorant-OFL.txt), from [the font's upstream repository](https://github.com/CatharsisFonts/Cormorant/blob/master/OFL.txt) |
| Geist and Geist Mono 1.600 | `apps/macos/Talkie/Resources/Fonts/` | [Retained OFL](docs/legal/third-party/Geist-1.600-OFL.txt), from [upstream 1.6.0](https://github.com/vercel/geist-font/blob/1.6.0/OFL.txt) |
| JetBrains Mono 2.304 | `apps/macos/Talkie/Resources/Fonts/`, `apps/macos/TalkieKit/Sources/TalkieKit/Resources/Fonts/` | [Retained OFL](docs/legal/third-party/JetBrainsMono-2.304-OFL.txt), from [upstream 2.304](https://github.com/JetBrains/JetBrainsMono/blob/v2.304/OFL.txt) |
| Monaspace Neon 1.301 | `apps/macos/Talkie/Resources/Fonts/Monaspace Neon Var.ttf` | [Retained OFL and reserved font names](docs/legal/third-party/Monaspace-1.301-OFL.txt), from [upstream 1.301](https://github.com/githubnext/monaspace/blob/v1.301/LICENSE) |

The Cormorant notice was matched to the copyright holders and OFL version
embedded in the bundled font. Its source link is an upstream branch file, not a
claim that the binary was reproduced from a particular commit.

## Hudson and the editor SDK

Both native macOS projects use Hudson at revision
`a713d03f050e2e9f317450c65fa5d0422b804b06`.
See the [license at the native pin](https://github.com/hudsonkit/hudson/blob/a713d03f050e2e9f317450c65fa5d0422b804b06/LICENSE.md).

The editor uses a separate archive, `services/editor/ui/vendor/hudsonkit-0.4.0-57e71397.tgz`.
It includes its [Apache license](docs/legal/third-party/Hudson-57e71397-LICENSE.md)
and [NOTICE](docs/legal/third-party/Hudson-57e71397-NOTICE.md).
[Build inputs and reproduction instructions](services/editor/ui/vendor/README.md)
are checked in beside the archive. This replaces the former FSL artifact with
a build of the Apache source; it does not relabel that older artifact.

Native setup disables Hudson's unused optional voice and terminal packages.
Talkie's transcription dependencies and its direct Termini integration remain.
The unused native OpenScout capability adapters and dependency were removed;
Talkie's Scout protocol integration remains.

## Agent execution

`@talkie/agent-runtime` and its native installer pin
`@openscout/agent-sessions@0.2.78`, whose public npm archive includes Apache-2.0.
The [exact package license](docs/legal/third-party/agent-sessions-0.2.78-LICENSE.txt)
is retained here. The runtime is fetched during installation rather than copied
into this repository. Its own dependencies retain their separate terms.

Claude Code is an optional, separately installed tool. The server resolves
`claude` from PATH or `TALKIE_CLAUDE_BIN`; it does not bundle or implicitly
install it. Install and authenticate external agent tools under their own terms.

## Other dependencies and distribution boundaries

- SwiftPM and npm dependencies keep their own licenses. Preserve their license,
  copyright, attribution, and NOTICE files as applicable. FluidAudio uses
  Apache-2.0; WhisperKit and GRDB use MIT in the inspected pinned versions.
- Termini 0.1.2 includes Ghostty binary artifacts. Its
  [versioned third-party notices](https://github.com/hudsonkit/Termini/blob/57cf01c4b1efa821fa8cfd944ae95c63f2fd35a7/THIRD_PARTY_NOTICES.md)
  identify Ghostty's MIT notice. Include the notices for the specific Termini and
  Ghostty artifacts you redistribute.
- Speech model weights are downloaded separately. Check the model publisher's
  terms for the exact model before redistributing weights; a runtime library's
  license does not establish a model's license.
- Retained provider logos and product icons identify integrations. The source
  license does not grant trademark rights or imply endorsement.

A source inventory and a passing build do not establish complete notice
inclusion in a compiled distribution.
