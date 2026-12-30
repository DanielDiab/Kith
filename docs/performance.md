# Where the time goes

Measured on 29 December 2026 on a MacBook Pro (Mac17,2), Apple M5, 10 cores, 24 GB, plugged in, macOS 27.2.1, Ollama 0.32.5 with `qwen3:8b` (Q4_K_M). Synthetic week, privacy `ownHardware`. Seconds, as **median (worst)**. The tool is `kith-bench`: it runs the app's own agent and changes nothing in it.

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

**And none of Qwen's time was needed.** In all six runs the on-device model had the right event held, with its warnings, in the first 3 to 5 seconds. What failed was its sentence: "se ha creado", then no mention of the confirmation. That sent the request to Qwen, which proposed the same event again and, in four of the five warm runs, had its own wording rejected ("programado"). The recorded take of 85.1 s was the same: four calls, 1,608 tokens, 76 of the 80 s in Qwen spent generating.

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

Two of those are fast and not good: the call was titled "Cálculo con Mateo", and the answer to "dime si se cruza" left the overlap to the card. The on-device model did both; neither is new, and no check catches them yet.

### 3. Loading the model early: dropped

Loading takes 0.8 s when macOS has the file cached and up to 2.8 s when it doesn't. Preloading removed that stage and the total didn't move: 18.1 s against 18.0 s cold (three runs of "¿Qué tengo hoy?" each). It would hold 5.9 GB from the first keystroke, and creating an event usually never reaches that model. Ollama already keeps it for five minutes after each use and then lets go.

### 4. Context: a wrong number, fixed

Kith told the router that Qwen had 32,768 tokens. Ollama gives it 4,096 on this Mac, and `/v1` can't ask for more. Kith neither trims nor over-reserves, but when a prompt doesn't fit, Ollama drops the oldest messages without an error: of a 5,600-token conversation it read 45. Kith's prompts in these tests stayed under 2,500, so nothing was being lost here. The router now uses the number Ollama reports. This saves no time. A bigger window would need `/api/chat`: 8,192 tokens take 6.6 GB and 16,384 take 7.4 GB.

### 5. Reusable prompt: dropped

With a real clock, the minute near the top makes Ollama read almost everything again: 37 tokens reused out of about 1,000. Moving the date and time next to the person's message, for Qwen only, reused 819 and cut 1.3 s per question (2.8 to 1.5 s reading). Its evals gave 12, 12 and 11: the miss was a week question that ended with no answer. One miss can be chance, but the rule was that evals don't go down.

## Now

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

## Run it

```bash
ollama serve > /tmp/ollama.log 2>&1 &
swift run kith-bench --log /tmp/ollama.log --runs 5 --out timings.jsonl      # model loaded
swift run kith-bench --log /tmp/ollama.log --runs 1 --cold                  # unloads qwen3:8b first
```
