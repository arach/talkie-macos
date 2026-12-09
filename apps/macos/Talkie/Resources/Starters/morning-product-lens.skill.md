---
id: 00000000-0000-0000-0000-000000000041
name: Productize Memo
description: Turn this voice memo into a source-linked Product Lens document for review and iteration.
icon: lightbulb.max.fill
color: orange
maintainer: talkie
isEnabled: true
---

WITH dictation
      ↳ morning memo

DO product.lens
      ↳ output: structured Markdown product brief
      ↳ sections: thesis, memo signals, product bets by horizon, experience implications, open questions, next moves
      ↳ evidence: clearly separate facts stated in the memo from inferred product analysis
      ↳ style: concise, specific, and ready for human iteration

DO library.note
      ↳ title: Product Lens — {{DATE}}
      ↳ content: {{PREVIOUS_OUTPUT}}
      ↳ open: true
