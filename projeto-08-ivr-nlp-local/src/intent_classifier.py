#!/usr/bin/env python3
"""
intent_classifier.py — Classificador de intent por regras + lematização spaCy.

Cobre 5 intents:
    saldo, segunda_via, atendente, encerrar, fallback

Sem ML, sem treino — heurística de palavras-chave aplicada sobre lemas.
Latência típica: 5-15 ms por frase em CPU.

Para escalar para 15+ intents com slots complexos, migrar para Rasa.
"""

from __future__ import annotations

import logging
import re
from typing import Any

import spacy
from spacy.language import Language

log = logging.getLogger("intent")

INTENTS: dict[str, set[str]] = {
    "saldo":       {"saldo", "limite", "credito", "quanto", "valor", "consultar"},
    "segunda_via": {"fatura", "boleto", "segunda", "via", "duplicata", "pdf"},
    "atendente":   {"atendente", "humano", "pessoa", "operador", "falar", "alguem"},
    "encerrar":    {"obrigado", "obrigada", "tchau", "desligar", "encerrar", "valeu"},
}

NUM_RE = re.compile(r"\b(\d{1,5})\b")


def load_nlp() -> Language:
    """Carrega o modelo pt_core_news_sm. Use pt_core_news_md se houver RAM."""
    try:
        return spacy.load("pt_core_news_sm")
    except OSError:
        log.error("spaCy model pt_core_news_sm not installed. Run: "
                  "python -m spacy download pt_core_news_sm")
        raise


def classify_intent(nlp: Language, text: str) -> tuple[str, dict[str, Any]]:
    """
    Retorna (intent, slots).

    slots inclui:
        raw   — texto original
        lemmas — set de lemas (debug)
        numero — primeiro número detectado (se aplicável)
    """
    if not text or len(text.strip()) < 2:
        return "fallback", {"raw": text, "reason": "empty"}

    doc = nlp(text.lower())
    lemmas = {tok.lemma_ for tok in doc if not tok.is_stop and tok.is_alpha}

    matches: list[tuple[str, int]] = []
    for intent, keywords in INTENTS.items():
        overlap = lemmas & keywords
        if overlap:
            matches.append((intent, len(overlap)))

    if not matches:
        return "fallback", {"raw": text, "lemmas": list(lemmas)}

    # Maior interseção vence (tie-break: ordem dos INTENTS)
    matches.sort(key=lambda x: -x[1])
    intent = matches[0][0]

    slots: dict[str, Any] = {"raw": text, "lemmas": list(lemmas)}
    num = NUM_RE.search(text)
    if num:
        slots["numero"] = int(num.group(1))

    return intent, slots


if __name__ == "__main__":
    # Smoke test rápido
    nlp = load_nlp()
    samples = [
        "qual meu saldo",
        "preciso da segunda via do boleto",
        "quero falar com atendente",
        "obrigado, pode desligar",
        "blablabla coisa estranha",
    ]
    for s in samples:
        print(s, "→", classify_intent(nlp, s))
