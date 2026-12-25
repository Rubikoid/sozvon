"""Whisper prompt (initial_prompt) for a specific call.

The model has ~224 tokens of prompt context; it silently drops the excess and degrades near
the limit: at 196 tokens a short utterance turned into garbage "ru, c'f-5,2,0,0,0...".
Hence a 120-token budget and this priority: base, project, call keywords,
then project and common terms, while they fit.
"""
PROMPT_MAX_TOKENS = 120

# A Russian base pulls Whisper toward Russian: other languages get their own base or none.
BASE_PROMPTS = {
    "ru": "Деловой созвон на русском.",
    "en": "A business call in English.",
    "uk": "Діловий дзвінок українською мовою.",
    "de": "Ein Geschäftsgespräch auf Deutsch.",
    "es": "Una llamada de negocios en español.",
}
LABELS = {
    "ru": {"project": "Проект", "terms": "Термины"},
    "en": {"project": "Project", "terms": "Terms"},
}

_tokenizer = None


def count_tokens(text: str) -> int:
    """Whisper tokens (mlx-whisper multilingual tokenizer, without loading the model)."""
    global _tokenizer
    if _tokenizer is None:
        from mlx_whisper.tokenizer import get_tokenizer
        _tokenizer = get_tokenizer(multilingual=True, num_languages=100, language="ru", task="transcribe")
    return len(_tokenizer.encode(" " + text))


def split_keywords(keywords: str) -> list:
    return [k.strip() for k in (keywords or "").replace(";", ",").split(",") if k.strip()]


def whisper_context(context, language):
    """Return the full prompt and a short retry without keywords or terms."""
    labels = LABELS["ru" if language in (None, "ru") else "en"]
    project = context.get("project") or {}
    head = BASE_PROMPTS.get(language, "")
    if project.get("title"):
        head = f"{head} {labels['project']}: {project['title']}.".strip()
    call = context["call"]
    kw = split_keywords(call["topic"]) + split_keywords(call["terms"])
    items = kw + split_keywords(project.get("vocabulary", {}).get("terms", ""))
    items += split_keywords(context["common"]["terms"])
    seen, picked = set(), []
    for it in items:
        if not isinstance(it, str) or not it.strip() or it.lower() in seen:
            continue
        cand = f"{head} {labels['terms']}: " + ", ".join(picked + [it]) + "."
        if count_tokens(cand) > PROMPT_MAX_TOKENS:
            if it in kw:
                continue  # skip a keyword that is too long, try the rest
            break
        seen.add(it.lower())
        picked.append(it)
    full = f"{head} {labels['terms']}: " + ", ".join(picked) + "." if picked else head
    return full.strip(), head
