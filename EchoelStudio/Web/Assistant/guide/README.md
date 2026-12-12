# EchoelAI offline source guide

The browser accepts a question in German or English. A trained multinomial logistic regression selects one of nine reviewed source cards or asks the reader to choose a topic. It uses binary TF–IDF word and character features, 8-bit fitted weights, a separately learned clarification class and a fixed score cutoff. The score selects a passage. It does not measure the truth of a claim. This model has no text generator, tool handlers, search engine, user memory or API client. Following a source link is a separate user action.

## Data

The 182 manually specified training queries in `train.tsv` are synthetic technical fixtures written for this model. Training also reads the German and English titles and summaries of all nine cards, for 200 examples. The five existing project cards are compiled from the reviewed manifest. Four additions quote or summarize sections of the same product law and the existing public assistant interface. Each answer has a source URL pinned to a Git commit and line. The packager verifies the source bytes and a unique anchor before writing the browser edition. The trained model records a digest of its complete ordered training set.

The input list is explicit. No song, sensor reading, chat, user prompt log, private repository export, external video, downloaded model or API output enters training. Typing in the guide does not update the model.

## Reproduce

From the repository root, using the training environment's Python 3.12, NumPy 2.3.5, SciPy 1.17.0, scikit-learn 1.8.0 and Node with global atob:

```sh
OPENBLAS_NUM_THREADS=1 python EchoelStudio/Web/Assistant/guide/train.py
node EchoelStudio/Web/Assistant/guide/evaluate.js development
node EchoelStudio/Web/Assistant/guide/evaluate.js
python EchoelStudio/Web/Assistant/build.py --portable EchoelAI-Offline.html
```

Open the file in a browser with JavaScript enabled, expand **Ask EchoelAI offline**, then ask a question or choose a suggested topic. The language selector controls the answer language. Hosted builds use the same local weights. Training dependencies are not needed to package or run the guide. The separate optional model server in the portable assistant is outside the scope of these weights.

## Evaluation

Development and final fixtures are separate from training and contain 48 queries each. The Node runner scores the shipped, quantized JavaScript predictor. On the final fixtures it selected the intended card for 32 of 36 questions, offered topic selection for the other four and returned clarification on all 12 unsupported requests. German decisions were correct in 21 of 24 cases and English decisions in 23 of 24. The inspected development set scored 38 of 48, including one spurious spatial-audio match on a headphone shopping question. These small, author-written fixtures measure topic routing only. Real users, research synthesis, physical devices and accessibility with assistive technology need separate evaluation.
