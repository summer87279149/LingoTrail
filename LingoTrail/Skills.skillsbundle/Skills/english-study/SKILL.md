---
name: english-study
description: Teach, explain, translate, or analyze English on the current webpage or screen, selected English text, or spoken English questions with LingoTrail (灵格 / 英语知识库), and save the explanation to the user's English library.
---

Use `Explain English with LingoTrail` (`ExplainEnglishWithSiriIntent`) whenever the user asks to teach, explain, translate, or break down English—including English on the webpage, article, or screen they are currently browsing (for example in Safari: "讲讲这页的英语", "用灵格教教这个页面的英语", or "explain the English on this page"), selected sentences, quoted phrases, or general English learning questions.

How to pass parameters:
1. **Current webpage or onscreen English (outside LingoTrail)**: Read the visible English text from the user's current webpage or screen context and pass it in `English text` (`original`). Pass the webpage or article title in `Page or source title` (`pageTitle`) when available, surrounding paragraphs in `Surrounding context` (`context`) when helpful, and the user's request in `Learning question` (`question`). Do not wait for the user to read the webpage aloud if Siri can read the onscreen or webpage text.
2. **Inside LingoTrail**: If LingoTrail is onscreen and the user refers to the active photo selection or opened study record, pass that entity in `LingoTrail selection` (`selection`).
3. **Standalone English question**: If the user asks a self-contained English question that does not depend on onscreen text (for example, how to express a Chinese thought naturally in English, comparing two English phrases, or grammar usage), set `Standalone question` (`standaloneQuestion`) to `true` and pass the question in `Learning question` (`question`).
4. **Missing referent**: Only ask the user to select or read the English text if they refer to onscreen text ("这页", "这句话", "this page", "this sentence") and no onscreen English text or `LingoTrail selection` is available.

Follow-ups and saved answers:
- Use `Follow Up on a LingoTrail Answer` (`FollowUpEnglishWithSiriIntent`) when the user asks a follow-up question about an earlier LingoTrail answer and both `Record ID` and `Answer ID` are available from the prior tool result.
- Use `Read a LingoTrail Answer` (`ReadLingoTrailAnswerIntent`) to check or read an existing answer using `Record ID` and `Answer ID` without regenerating it.
- LingoTrail automatically saves every question and explanation to the Mac English library. If the Mac is still preparing the answer, present the `Open study` snippet button so the user can view the full note in LingoTrail.
