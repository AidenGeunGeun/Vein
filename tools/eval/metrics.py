"""Errors of one transcript against what was said.

Each metric gives (errors, size); the rate of a set is the sum of errors over the sum of sizes.
"""

import json
import re
import unicodedata
from functools import cache
from pathlib import Path

import jiwer.transforms as jt
import regex
from huggingface_hub import hf_hub_download
from rapidfuzz.distance import Levenshtein
from transformers.models.whisper.english_normalizer import BasicTextNormalizer, EnglishTextNormalizer

from eval.speech import Clip, Mixed

HIKE_WORDS = jt.Compose(
    [
        jt.ToLowerCase(),
        jt.ExpandCommonEnglishContractions(),
        jt.RemoveKaldiNonWords(),
        jt.SubstituteWords({"—": " "}),
        jt.RemovePunctuation(),
        jt.RemoveWhiteSpace(replace_by_space=True),
        jt.RemoveMultipleSpaces(),
        jt.Strip(),
        jt.ReduceToSingleSentence(),
        jt.ReduceToListOfListOfWords(),
    ]
)


def letters(text: str) -> str:
    """Letters and digits only, in lower case: spacing and punctuation vary between correct transcripts."""
    text = unicodedata.normalize("NFKC", text).lower()
    return "".join(char for char in text if unicodedata.category(char)[0] in "LNM")


def cer(reference: str, text: str) -> tuple[float, float]:
    expected = letters(reference)
    return Levenshtein.distance(expected, letters(text)), len(expected)


@cache
def english_normalizer() -> EnglishTextNormalizer:
    spelling = Path(hf_hub_download("openai/whisper-tiny.en", "normalizer.json"))
    return EnglishTextNormalizer(json.loads(spelling.read_text()))


def basic_normal(text: str) -> str:
    """Whisper's normalizer for other languages, which would drop what stands in brackets. FLEURS' speakers read it aloud."""
    return BasicTextNormalizer()(re.sub(r"[()\[\]]", " ", text))


def wer(language: str, reference: str, text: str) -> tuple[float, float]:
    """With Whisper's normalizers, for English as on the Open ASR Leaderboard."""
    normal = english_normalizer() if language == "en" else basic_normal
    expected = normal(reference).split()
    return Levenshtein.distance(expected, normal(text).split()), len(expected)


def hike_normal(text: str) -> str:
    return " ".join(HIKE_WORDS(text)[0])


def latin_loanwords(text: str, mixed: Mixed) -> str:
    for hangul, latin in mixed.loanwords:
        text = text.replace(hangul, latin)
    return text


def mer(mixed: Mixed, text: str) -> tuple[float, float]:
    """HiKE's mixed error rate: a Hangul syllable or a Latin word is one token. HiKE averages the rates of clips."""

    def tokens(text: str) -> list[str]:
        return re.sub(r"([\uAC00-\uD7A3])", r" \1 ", text).split()

    expected = tokens(latin_loanwords(mixed.normalized, mixed))
    heard = tokens(hike_normal(latin_loanwords(text, mixed)))
    return Levenshtein.distance(expected, heard) / len(expected), 1


def pier(mixed: Mixed, text: str) -> tuple[float, float]:
    """HiKE's point-of-interest error rate: only errors at the words around a switch between languages count."""
    expected, points = [], set()
    for word in re.finditer(r"<tag (.*?)>|(\S+)", latin_loanwords(mixed.points, mixed)):
        tagged = (word[1] or word[2]).split()
        if word[1]:
            points.update(range(len(expected), len(expected) + len(tagged)))
        expected += tagged
    heard = hike_normal(latin_loanwords(text, mixed))
    heard = regex.sub(r"([A-Za-z0-9]+)(?=\p{Script=Hangul})", r"\1 ", heard).split()
    end = "뷁"  # HiKE's own end marker, so that insertions after the last word belong to no point
    edits = Levenshtein.editops([*expected, end], [*heard, end])
    return sum(edit.src_pos in points for edit in edits) / max(len(points), 1), 1


def metrics(clip: Clip) -> dict:
    """The metrics that apply to a clip, by name; none when nobody wrote down what was said."""
    reference = clip.reference
    if reference is None:
        return {}
    if clip.mixed is not None:
        mixed = clip.mixed
        return {"MER": lambda text: mer(mixed, text), "PIER": lambda text: pier(mixed, text)}
    if clip.language in ("ja", "ko", "zh"):
        return {"CER": lambda text: cer(reference, text)}
    return {"WER": lambda text: wer(clip.language, reference, text)}
