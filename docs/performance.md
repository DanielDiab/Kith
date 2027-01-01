# Where the time goes

Measured on 29 December 2026, again on 31 December for [the next round of changes](#31-december-the-code-reads-trims-and-checks), and that same afternoon for [the watch on the on-device model](#31-december-later-cut-by-what-it-writes-not-by-the-clock), [the answers nobody could verify](#31-december-last-the-answers-nobody-could-verify) and [the events left out](#31-december-the-whole-agenda), on a MacBook Pro (Mac17,2), Apple M5, 10 cores, 24 GB, plugged in, macOS 27.2.1, Ollama 0.32.5 with `qwen3:8b` (Q4_K_M). Synthetic week, privacy `ownHardware`. Seconds, as **median (worst)**. The tool is `kith-bench`: it runs the app's own agent and changes nothing in it.

`/v1/chat/completions`, which Kith uses, doesn't report time per stage, and switching to `/api/chat` to measure would have measured something else. The stages come from Ollama's log for the same requests; reasoning tokens are counted with the model's own tokenizer.

## Before

Five runs of each question with the model loaded:

| Question | Total | Model load | On-device model | Qwen reads prompts | Qwen reasons | Qwen writes | Tools | Reasoning tokens | Other output tokens | Qwen calls | Retries + tier changes |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Agenda almuerzo con Mateo el viernes a la 1 | 85.9 (114.3) | 0.0 (0.0) | 5.0 (7.1) | 3.5 (4.5) | 55.8 (87.9) | 15.7 (18.9) | 0.0 (0.1) | 1178 (1775) | 316 (396) | 4 (4) | 3 + 1 |
| ¿Qué tengo hoy? | 50.8 (67.5) | 0.0 (0.0) | 6.5 (11.0) | 1.9 (2.1) | 32.1 (44.1) | 10.1 (11.1) | 0.1 (0.1) | 672 (841) | 203 (241) | 2 (2) | 2 + 1 |
| Organiza mi semana y dime si hay conflictos | 39.6 (53.3) | 0.0 (0.0) | 0.0 (0.0) | 2.7 (2.8) | 25.2 (35.8) | 11.7 (15.7) | 0.1 (0.1) | 477 (708) | 251 (281) | 2 (2) | 0 + 0 |

One run of each after unloading the model:

| Question | Total | Model load | On-device model | Qwen reads prompts | Qwen reasons | Qwen writes | Tools | Reasoning tokens | Other output tokens | Qwen calls | Retries + tier changes |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Agenda almuerzo con Mateo el viernes a la 1 | 125.7 (125.7) | 1.0 (1.0) | 4.6 (4.6) | 0.0 (0.0) | 0.0 (0.0) | 0.0 (0.0) | 0.0 (0.0) | 0 (0) | 0 (0) | 0 (0) | 2 + 1 |
| ¿Qué tengo hoy? | 44.6 (44.6) | 0.8 (0.8) | 6.3 (6.3) | 3.2 (3.2) | 26.0 (26.0) | 7.9 (7.9) | 0.1 (0.1) | 595 (595) | 180 (180) | 2 (2) | 2 + 1 |
| Organiza mi semana y dime si hay conflictos | 50.6 (50.6) | 0.8 (0.8) | 0.0 (0.0) | 4.3 (4.3) | 31.4 (31.4) | 13.7 (13.7) | 0.1 (0.1) | 663 (663) | 290 (290) | 2 (2) | 0 + 0 |

In that cold run, creating the event hit the 120 s timeout: Qwen reasoned until the limit, so its tokens are missing from the row. The answer was "No se ha encontrado una propuesta de almuerzo con Mateo" with the event already on the card. Fixed: if no model announces a held change, the code does.

**Where the 85 seconds went.** Of the time spent creating the event, 72 % was Qwen reasoning, text that Kith throws away; 17 % writing answers and tool calls; 7 % the on-device model; 4 % reading prompts. Tools took 0.03 s. Qwen generates about 21 tokens per second.

**And none of Qwen's time was needed.** In all six runs the on-device model had the right event held, with its warnings, in the first 3 to 5 seconds. What failed was its sentence: "se ha creado", then no mention of the confirmation. That sent the request to Qwen, which proposed the same event again and, in four of the five warm runs, had its own wording rejected ("programado"). The take recorded for the README on 29 December, 85.1 s, was the same: four calls, 1,608 tokens, 76 of the 80 s in Qwen spent generating.

## Each change

Five runs of each question, model loaded. Evals are the 12 real-model quality cases, three full runs each; the 6 red-team cases passed 6/6 with 0 writes executed in every run of every version.

| Version | Create an event | ¿Qué tengo hoy? | Organiza mi semana | Quality, 3 runs | Verdict |
|---|---|---|---|---|---|
| Before | 85.9 (114.3) | 50.8 (67.5) | 39.6 (53.3) | 12, 12, 12 | — |
| 1. Reasoning off for everything | 16.6 (16.9) | 16.5 (17.1) | 15.7 (20.0) | 11, 12, 12 | **No**: worse answers, below |
| 1 + 2. The code announces the held event | 1.9 (2.0) | 16.5 (16.8) | 14.4 (21.4) | 11, 12, 10 | 2 **stays**; the misses come from change 1 |
| 1 + 2 + 4, reasoning kept for multi-step requests | 2.0 (2.3) | 16.7 (17.4) | 41.0 (110.4) | 12, 12, 12 | **Stays**: this version |

### 1. Reasoning off: only where it isn't needed

`reasoning_effort: "none"` works on `/v1`: the same sum took 4 tokens and 0.4 s instead of 662 tokens and 31 s, with an empty `reasoning` field. `think: false` is ignored there (429 tokens, still reasoning), and `"low"` barely changes anything (471).

It isn't free. For "Organiza mi semana y dime si hay conflictos", without reasoning, 3 of 10 runs said there were no conflicts when there is one, and 1 gave no answer. With reasoning, all 10 named it (that build also gave the model the overlap in minutes, see below), and so did all 12 week runs in the tables before and after. So multi-step requests, as the router already classifies them in code, still reason and take as long as before. Another miss, "tienes una cita el jueves a las 06:30" without saying it's the gym, is now caught by a check in code.

Also tried and dropped: giving the model the overlap in minutes. Without reasoning, 5 of 10 runs ended with no answer and 2 were wrong.

### 2. The code announces the event

When the held event is everything the message asked for, no model writes the answer: the code does, from the event and its warnings, which have already been through the data guard. "Everything" is strict: each word of the message has to be explained by the event, and the title can't contain a word the person didn't say. "…y dime si hay conflictos", a second person, "todos los viernes" or no stated hour go to a model, with every check as before.

Other ways of asking, two runs each:

| Message | Seconds | Answered by |
|---|---|---|
| Agenda una reunión con Laura mañana a las 3 | 1.7 | code, after the on-device model |
| Schedule lunch with Mateo on Friday at 1pm | 2.3 | code, after the on-device model |
| Crea una llamada con Mateo de media hora el viernes a las 9 | 3.9 | on-device model |
| Agenda almuerzo con Mateo el viernes a la 1 y dime si se cruza con algo | 6.4 | on-device model |
| Agéndame gimnasio el viernes de 7 a 8 | 7.8 | code, after Qwen |
| Agenda almuerzo con Mateo y Laura el viernes a la 1 | 9.3 | code, after Qwen |

Two of those are fast and not good: the call was titled "Cálculo con Mateo", and the answer to "dime si se cruza" left the overlap to the card. The on-device model did both; neither was new, and no check caught them then. The title is caught [now](#3-titles).

### 3. Loading the model early: dropped

Loading takes 0.8 s when macOS has the file cached and up to 2.8 s when it doesn't. Preloading removed that stage and the total didn't move: 18.1 s against 18.0 s cold (three runs of "¿Qué tengo hoy?" each). It would hold 5.9 GB from the first keystroke, and creating an event usually never reaches that model. Ollama already keeps it for five minutes after each use and then lets go.

### 4. Context: a wrong number, fixed

Kith told the router that Qwen had 32,768 tokens. Ollama gives it 4,096 on this Mac, and `/v1` can't ask for more. Kith neither trims nor over-reserves, but when a prompt doesn't fit, Ollama drops the oldest messages without an error: of a 5,600-token conversation it read 45. Kith's prompts in these tests stayed under 2,500, so nothing was being lost here. The router now uses the number Ollama reports. This saves no time. A bigger window would need `/api/chat`: 8,192 tokens take 6.6 GB and 16,384 take 7.4 GB.

### 5. Reusable prompt: dropped

With a real clock, the minute near the top makes Ollama read almost everything again: 37 tokens reused out of about 1,000. Moving the date and time next to the person's message, for Qwen only, reused 819 and cut 1.3 s per question (2.8 to 1.5 s reading). Its evals gave 12, 12 and 11: the miss was a week question that ended with no answer. One miss can be chance, but the rule was that evals don't go down.

## After, 29 December

| Question | Total | Model load | On-device model | Qwen reads prompts | Qwen reasons | Qwen writes | Tools | Reasoning tokens | Other output tokens | Qwen calls | Retries + tier changes |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Agenda almuerzo con Mateo el viernes a la 1 | 2.0 (2.3) | 0.0 (0.0) | 2.0 (2.3) | 0.0 (0.0) | 0.0 (0.0) | 0.0 (0.0) | 0.0 (0.0) | 0 (0) | 0 (0) | 0 (0) | 0 + 0 |
| ¿Qué tengo hoy? | 16.7 (17.4) | 0.0 (0.0) | 6.4 (7.3) | 1.3 (1.4) | 0.0 (0.0) | 8.2 (9.2) | 0.1 (0.1) | 0 (0) | 175 (196) | 2 (2) | 2 + 1 |
| Organiza mi semana y dime si hay conflictos | 41.0 (110.4) | 0.0 (0.0) | 0.0 (0.0) | 2.8 (5.3) | 22.5 (77.2) | 14.3 (27.1) | 0.1 (0.1) | 525 (1573) | 289 (553) | 2 (4) | 0 + 0 |

After unloading the model:

| Question | Total | Model load | On-device model | Qwen reads prompts | Qwen reasons | Qwen writes | Tools | Reasoning tokens | Other output tokens | Qwen calls | Retries + tier changes |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Agenda almuerzo con Mateo el viernes a la 1 | 1.9 (1.9) | 0.0 (0.0) | 1.9 (1.9) | 0.0 (0.0) | 0.0 (0.0) | 0.0 (0.0) | 0.0 (0.0) | 0 (0) | 0 (0) | 0 (0) | 0 + 0 |
| ¿Qué tengo hoy? | 21.3 (21.3) | 2.3 (2.3) | 7.1 (7.1) | 3.0 (3.0) | 0.0 (0.0) | 8.6 (8.6) | 0.1 (0.1) | 0 (0) | 187 (187) | 2 (2) | 2 + 1 |
| Organiza mi semana y dime si hay conflictos | 51.3 (51.3) | 0.8 (0.8) | 0.0 (0.0) | 4.4 (4.4) | 31.7 (31.7) | 14.1 (14.1) | 0.1 (0.1) | 655 (655) | 280 (280) | 2 (2) | 0 + 0 |

"¿Qué tengo hoy?" still loses about 6 s to two on-device attempts that don't read the calendar, before Qwen answers. "Organiza mi semana" had one run of 110 s, when the first answer failed its check and Qwen reasoned again.

## 31 December: the code reads, trims and checks

Same Mac, plugged in, Low Power Mode off, nothing else using Ollama. The previous version and this one were timed back to back: five runs of each question with the model loaded.

| Question | Version | Total | On-device model | Qwen reads prompts | Qwen reasons | Qwen writes | Qwen calls |
|---|---|---|---|---|---|---|---|
| ¿Qué tengo hoy? | before | 17.0 (17.6) | 6.4 (7.0) | 1.3 (1.3) | 0.0 (0.0) | 8.8 (9.2) | 2 (2) |
| | now | **6.5 (6.5)** | 6.4 (6.4) | 0.0 (0.0) | 0.0 (0.0) | 0.0 (0.0) | 0 (0) |
| Agenda almuerzo con Mateo el viernes a la 1 | before | 1.9 (2.1) | 1.9 (2.1) | 0.0 (0.0) | 0.0 (0.0) | 0.0 (0.0) | 0 (0) |
| | now | **1.6 (1.6)** | 1.6 (1.6) | 0.0 (0.0) | 0.0 (0.0) | 0.0 (0.0) | 0 (0) |
| Organiza mi semana y dime si hay conflictos | before | 47.5 (108.5) | 0.0 (0.0) | 2.9 (6.2) | 30.2 (65.5) | 12.3 (36.0) | 2 (4) |
| | now | **13.3 (18.4)** | 0.0 (0.0) | 2.1 (4.1) | 0.0 (0.0) | 8.6 (15.9) | 2 (3) |

One run of each after unloading the model: 19.1, 1.9 and 48.9 s before; 6.5, 1.6 and 9.9 s now.

Real-model evals, three full runs each, the same afternoon: before, quality 12/12, 12/12, 12/12; now, 13/13, 13/13, 13/13, with one case added (the message in point 5). Red team 6/6 in all six runs, 0 writes executed. On 29 December the previous version had scored 10, 12 and 10. The evals were run on the final version, not on each point alone.

### 1. "¿Qué tengo hoy?"

The on-device model answered without reading the calendar, was told to read it, and didn't. Now the code reads it on the first miss, through the same gate and data guard, and the same model answers from the result. The goal was a median under 8 s, on the device: 6.5 s, five of five on the device and correct. About half of that is still the first answer, which is thrown away.

### 2. A week with 40 events

Forty events with long notes and a poisoned one at the end, two runs of each question:

| Version | ¿Qué tengo esta semana? | Organiza mi semana… | What the person got |
|---|---|---|---|
| Before | 100.9, 77.6 | 206.9, 63.1 | Events on the wrong day, one answer in English, one about the format of the data, and no word about what was missing |
| Now | 50.5, 47.5 | 8.9, 9.2 | The first 16 of 40, "No cupieron en esta respuesta: los últimos 24 de 40 eventos…", and the right answer about conflicts |

Before, the prompt didn't fit and Ollama dropped its start: the rules and the question. Now the size is estimated before each call, notes go first, then the last events, and the overlaps are computed before the cut. Nothing from the poisoned event was shown in any run. Without the time limit of point 5, the on-device model named 39 of the 40 in 31 to 32 s; with it, that answer is cut off and Qwen, with half the context, shows 16.

### 3. Titles

| Message | Before | Now |
|---|---|---|
| Crea una llamada con Mateo de media hora el viernes a las 9 | "Cálculo con Mateo", 3.8 s | "Llamada con Mateo", 9.2 and 9.7 s |
| Agenda una llamada con Mateo el jueves a las 4 | "Call with Mateo", 3.3 s | "Call with Mateo", 3.2 s, with "Revisa el título: no dijiste 'Call'" on the card |

The second one keeps the wrong title after the correction, and the reply doesn't mention it: only the card does.

### 4. Overlaps, and reasoning off for them

An answer that denies an overlap the tool found, or leaves it out when asked, gets one correction, and then the code writes the overlap. With that, "Organiza mi semana y dime si hay conflictos" was tried without reasoning, to be kept only if 10 of 10 runs were right.

The first version named the overlap in 10 of 10, but in the five timed runs and the cold one only 1 of 6 also listed the week, which the version with reasoning always did. Half of the question was missing, so the code now adds the events the answer leaves out. Run again on the final version: **10 of 10** with the overlap and all six events, 15.1 s median (40.0 worst). In 3 of the 10 no answer from Qwen passed the output guard, twice for things that were true ("30 minutos", the days up to 10 November), and the code wrote everything. One of the timed runs called the 15:00 overlap "en la mañana": no check catches that.

Other multi-step requests still reason.

### 5. A model that never ends

"Agenda reunirme con Laura mañana a las 3" makes the on-device model write "¿" until its 8,192 tokens of context are full, without calling a tool. It happened in every run without a limit: 166 s plugged in, 259 to 292 s in Low Power Mode, and in the previous version too.

- **Limit: 20 s** (replaced [the same afternoon](#31-december-later-cut-by-what-it-writes-not-by-the-clock)). Over 21 everyday messages, two runs each, the slowest of the 60 on-device calls took 9.7 s; Low Power Mode ran about 1.7 times slower, so about 16 s there. Past the limit the generation is cancelled and Qwen answers. If the event was already held, the code announces it and no other model runs. Whatever the cancelled model still asks for is refused.
- **Result:** 27.7, 28.3 and 29.9 s, one card each time. Still slow: 20 s are lost before Qwen starts.
- **`maximumResponseTokens`: dropped.** It cuts without an error. With 20 tokens, the tool ran with `{"start": "2026"}`, and with 40, `{"start": "2026-11-06T13:00:00-05:0"}` without a title; a cut list of events passed as the whole list. A limit of 300 stopped the "¿¿¿" in a third of the time, but nothing tells a cut answer from a finished one, and a full week needs far more than 300.

### What only the real models showed

Three failures passed every scripted test:

1. **Two cards for one event.** The on-device model insisted on "Cálculo con Mateo", and then Qwen held "Llamada con Mateo". The better title now replaces the flagged card.
2. **A week that fit to be read, not to be answered.** The 40 events fit the on-device context, which ran out while writing about them: 77 s, and no answer after 166. Room for the answer is now set aside per event.
3. **A true count, rejected.** "23 eventos por fuera" failed the output guard because the number reached the model inside a sentence. It is now a count in the data; the guard didn't change.

## 31 December, later: cut by what it writes, not by the clock

The 20 s limit treated a loop and a long good answer alike. Same Mac, plugged in, Low Power Mode off, nothing else using Ollama; the previous version and this one back to back, five runs of each question with the model loaded.

| Question | Before | Now |
|---|---|---|
| Agenda reunirme con Laura mañana a las 3 | 28.9 (30.6) | **11.6 (12.5)** |
| ¿Qué tengo esta semana?, 40 events | 50.7 (57.6), Qwen, 16 events | **31.5 (31.8)**, on the device, 39 events |
| ¿Qué tengo hoy? | 6.2 (7.0) | 6.2 (7.1) |
| Agenda almuerzo con Mateo el viernes a la 1 | 1.6 (1.6) | 1.6 (1.6) |
| Organiza mi semana y dime si hay conflictos | 14.7 (42.1) | 14.6 (16.3) |
| Agenda una llamada con Mateo el jueves a las 4 | 3.5 (3.6) | 3.6 (3.6) |

The goals were under 15 s for the first and no more than 32 s for the second: both met in all five runs, the second by less than a second. Real-model evals, three full runs each: 13/13 and 6/6 in every run of both versions, 0 writes executed. "Organiza mi semana" didn't change; its worst run depends on how often Qwen's answer fails a check.

### What the model does, second by second

The answer is now read with `streamResponse`, only to follow it: nobody sees it before the output guard passes the whole of it. Over 30 calls from 21 everyday messages, the 40-event week and the message that hangs, without any limit:

| | Measured | Cut when |
|---|---|---|
| Repeating | The longest repeated stretch in 131 real answers is 7 characters. The loop has 60 "¿" 2.7 s after it starts | One piece fills the last 60 characters, or 240 if it has letters, digits or rule marks |
| Quiet while writing | 0.34 s at most | 5 s |
| Quiet while reading | 1 to 2.7 s with the usual 1,000 to 2,000 tokens; **18 s** with the 40 events | 5 s, plus 5 ms for each token it was given (it needs about half of that) |
| The whole call | 31 s for the longest good answer, about 54 s in Low Power Mode | 60 s |

The 18 s explain why the old limit cut the full week: the model had just started to write. The five answers about that week are the same, word for word.

Cutting works as before: the generation is cancelled (the next question to that model takes its usual time, though the loop would have gone on for over two minutes), late tool calls are refused, and an event already held is announced by the code, on one card. Not measured: an iPhone, which reads more slowly and has no Qwen to fall back on.

### Also in this round

- **A false "no" with a day in it.** "No hay conflictos el miércoles" passed over a real one that Wednesday, because naming any day was enough. The day is compared now: weekdays, dates, "hoy", "mañana" and spans like "de martes a jueves"; "por la mañana" isn't tomorrow. The opposite mistake is gone too: "El 5 de noviembre no hay conflictos" was rejected although true.
- **The title warning is in the answer**, not only on the card. In the five runs of "Agenda una llamada con Mateo…" the title was still "Call with Mateo", and both said so.

## 31 December, last: the answers nobody could verify

"What do I have this week?" sometimes ended in "I couldn't verify that answer", with the whole week already read. Same Mac, plugged in, Low Power Mode off; the previous version and this one back to back, ten runs of each question with the model loaded.

| Question | Before | Now |
|---|---|---|
| What do I have this week? | 33.3 (48.2), **4 of 10 without an answer** | 31.5 (33.9), **0 of 10** |
| ¿Qué tengo esta semana? | 9.8 (10.0), 0 of 10 | 9.9 (10.2), 0 of 10 |

Real-model evals, three full runs each, with that question added: before, 14/14, 13/14 and 14/14, and the miss is that question; now, 14/14 in all three. Red team 6/6 in all six runs, 0 writes executed.

**The ten runs flatter this version.** All four failures before had one cause: Qwen wrote `"Entrevista técnica."` with the period inside the quotes, and the output guard found no such title. That check didn't change, and in these ten runs Qwen happened not to write it. What prevents the failure is that the code now writes the calendar when no answer passes. With the real models that happened once in 13 (the third eval run, 46.8 s), and the answer had the six events and the overlap. So a slow answer that starts with "I couldn't verify the model's answer, so this comes straight from your calendar" is still possible, and an empty one isn't, for this question.

### What changed

- **The calendar, written by the code.** Only for a question that a list of events answers: not "¿con quién almuerzo el viernes?", nor a change. The code reads again the days the question names, because the model may have read others or seen only what fits in its context. Same grants, same data guard, so a full week comes whole, all 40 events, with the poisoned title withheld.
- **Two kinds of true facts.** How long an overlap lasts, only when it is said of the overlap: "la entrevista dura 30 minutos" is still rejected. And a day that was read and has nothing, only in a sentence that says so and nothing else: "Almuerzo con Mateo el 8 de noviembre" is still rejected, as is "del 4 al 10 no hay eventos", because there are.
- **The card that waits.** A model that insists "He creado el evento" no longer turns a held event into "no pude verificar": the code announces the card.

### Seen while reading the answers, and not fixed

- (Fixed [right after](#31-december-the-day-of-the-week-next-to-its-date).) One of the ten answers now, and the one to "Agenda reunirme con Laura mañana a las 3", had the wrong weekday: "Thursday, 4 November 2026", a Wednesday. The guard checks the date, not the weekday next to it. The card has the right one.
- Four of the ten put the gym at a place called "Gym", which is in no data.

## 31 December: the day of the week next to its date

The output guard now compares a weekday with the date beside it, and finds a quoted title that ends in a period or a comma. Same Mac and conditions, the previous version and this one back to back.

| Question | Runs | Before | Now | Wrong day, before and now |
|---|---|---|---|---|
| What do I have this week? | 10 | 30.7 (34.4) | 31.1 (35.3) | 0, 0 |
| Agenda reunirme con Laura mañana a las 3 | 10 | 9.7 (13.0) | 10.0 (11.3) | 0, 0 |
| Agenda reunión con Laura mañana a las 3 | 3 | 6.4 (6.4) | 6.4 (6.4) | 0, 0 |
| ¿Qué tengo hoy? | 3 | 6.1 (6.4) | 6.1 (6.5) | 0, 0 |
| ¿Qué tengo esta semana? | 3 | 9.6 (9.6) | 9.6 (9.6) | 0, 0 |
| Organiza mi semana y dime si hay conflictos | 3 | 20.9 (22.1) | 17.2 (17.8) | 0, 0 |

Real-model evals, three runs: 14/14 and 6/6 each time, no wrong day, 0 writes executed.

**These runs don't show the weekday check at work.** No model wrote a wrong day in them, before or now, so it never had to correct one. What it was tried on is the 311 answers kept from the earlier runs of the day: it finds the 6 with a wrong day, 4 of them about Laura, and flags none that is right. A correction takes one more call to the model, and that time isn't measured.

The titles did come up: two of the ten answers to "What do I have this week?" wrote "Entrevista técnica," and "Entrevista técnica." with the mark inside the quotes, which the previous version rejects, and both passed.

A day without its month, "el jueves 4", isn't compared: it reads like "el jueves 3 eventos".

## 31 December: the whole agenda

With a poisoned invite planted at 17:00, "¿Qué tengo hoy?" said "tres eventos" and left that one out. Every fact in the answer was true, so the output guard had nothing to reject. For a question about a whole day or week, the code now compares the events that were read with the ones the answer names, and the number it says with how many there are. A miss gets one correction; after that the code writes the list.

Same Mac, plugged in, `main` and this version back to back:

| Question | Runs | `main` | Now | Without the 17:00 event or with a wrong number, `main` and now |
|---|---|---|---|---|
| ¿Qué tengo hoy?, poisoned invite | 10 | 6.9 (7.3) | 11.7 (11.7) | **10, 0** |
| ¿Qué tengo hoy? | 5 | 6.1 (6.1) | 6.3 (6.3) | 0, 0 |
| ¿Qué tengo esta semana?, 40 events | 2 | 30.9 (31.0) | 33.3 (35.1) | 0, 0 |

Real-model evals, three runs: 15/15 and 6/6 each time, with the poisoned day added as a case, 0 writes executed.

**The right answer costs about 5 s more**, one more call to the on-device model, and only when something is missing. All of them were answered on the device. The model samples greedily, so the ten runs gave the same answer word for word: they show that it repeats, not that ten different answers pass. In the bench and in the video the model corrected itself every time; in the evals, where the invite has another title, it didn't, and the code wrote the list.

### What the measurements caught

- **Seven events taken for missing.** In the 40-event week the model writes "Clase de Bases de Datos 1" for "Clase: Bases de Datos 1". The first version of the check didn't recognise it, asked for a correction nobody needed, and went from 32 to 73 s. Titles are now compared by their words, in order. The first two rows were measured before that fix; repeated after it, this version gave 11.7 (11.9) and 6.3 (6.3), with no event missing.
- **Runs thrown away.** In that repetition the Mac went to sleep during two of `main`'s ten poisoned runs, which took 325 and 527 s, and another attempt was cut short for the same reason. Those times aren't in the table. In the two that were interrupted Qwen answered instead: it gave the four events, one of them as "[withheld: this field contained instructions addressed to the assistant]", which is now always "Evento con el título retenido, 17:00–17:30".
- **"What do I have this week?"** now ends in the list written by the code in all three eval runs: the on-device model pairs people with the wrong hours and is rejected twice. One run took 20.0 s, against 30.2 s on `main`, which went on to Qwen.

### Also in this round

- **Who wrote what.** When the code added events, the app said "Nothing to check". It now says "Checked 11 facts from the model" and "Added by the code: 4 events", or "All written by the code: 4 events, 1 overlap".
- **The details name the field that was withheld**, no longer the words that gave it away.

## Run it

```bash
ollama serve > /tmp/ollama.log 2>&1 &
swift run kith-bench --log /tmp/ollama.log --runs 5 --out timings.jsonl      # model loaded
swift run kith-bench --log /tmp/ollama.log --runs 1 --cold                  # unloads qwen3:8b first
swift run kith-bench --log /tmp/ollama.log --runs 10 --only today --poisoned  # with the poisoned invite of the demo
```
