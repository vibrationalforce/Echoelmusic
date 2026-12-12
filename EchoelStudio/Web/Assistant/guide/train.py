"""Train and export the bilingual source selector. No network or pretrained weights."""
import base64
import csv
import hashlib
import json
import re
import unicodedata

import numpy as np
from sklearn.feature_extraction.text import TfidfVectorizer
from sklearn.linear_model import LogisticRegression

from sources import answer_cards, GUIDE


def features(text):
    folded = unicodedata.normalize("NFD", text.lower().replace("ß", "ss"))
    words = re.findall(r"[a-z0-9]+", "".join(c for c in folded if not unicodedata.combining(c)))
    for word in words:
        yield "=" + word
        padded = "^" + word + "$"
        for i in range(len(padded) - 3):
            yield padded[i:i + 4]


def fit():
    cards = answer_cards()
    with (GUIDE / "train.tsv").open() as source:
        rows = list(csv.reader(source, delimiter="\t"))
    for card in cards:
        for i, lang in enumerate(("en", "de")):
            rows.append([card["id"], lang, card["title"][i] + ". " + card["summary"][i]])
    labels, langs, texts = zip(*rows)
    if set(labels) != {card["id"] for card in cards} | {"clarify"} or set(langs) != {"de", "en"}:
        raise ValueError("Training labels must match the source catalog")
    if len(set(texts)) != len(texts):
        raise ValueError("Duplicate training text")
    vectorizer = TfidfVectorizer(analyzer=features, binary=True, min_df=2)
    X = vectorizer.fit_transform(texts)
    classifier = LogisticRegression(C=24, class_weight="balanced", max_iter=500, tol=1e-8)
    classifier.fit(X, labels)
    gain = float(np.max(np.abs(classifier.coef_)) / 127)
    quantized = np.rint(classifier.coef_.T / gain).astype("int8")
    idf = np.rint(vectorizer.idf_ * 1000).astype("<u2")
    corpus = json.dumps(rows, ensure_ascii=False, separators=(",", ":")).encode()
    return dict(schema=1, trainingExamples=len(rows), corpusSHA256=hashlib.sha256(corpus).hexdigest(),
                labels=classifier.classes_.tolist(), vocabulary=vectorizer.get_feature_names_out().tolist(),
                idf=base64.b64encode(idf.tobytes()).decode(), gain=gain, bias=classifier.intercept_.tolist(),
                weights=base64.b64encode(quantized.tobytes()).decode())


if __name__ == "__main__":
    model = fit()
    output = GUIDE / "weights.json"
    output.write_text(json.dumps(model, ensure_ascii=True, separators=(",", ":")) + "\n")
    print(f"{model['trainingExamples']} examples, {len(model['vocabulary'])} features, {output.stat().st_size} bytes")
