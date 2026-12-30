"""
cosmosClient.py
---------------
Python bridge to NVIDIA Cosmos3, a vision-language reasoning model. Called from
MATLAB (CosmosClient class) via py.cosmosClient.CosmosClient().

Uses only the standard OpenAI chat-completions surface, so it is agnostic to the
serving stack behind the endpoint:

    Python (this file)
        |
    OpenAI-compatible API
        |
    Serving layer (vLLM, vLLM-Omni, TensorRT-LLM, NIM, ...)
        |
    Cosmos3 model
"""

import base64
import io
import json
import re

import numpy as np
from PIL import Image
from openai import OpenAI


DEFAULT_BASE_URL = "http://localhost:8000/v1"

_THINK_END = "</think>"
_MARKDOWN_FENCE_RE = re.compile(r"^```[a-z]*\n?|\n?```$", flags=re.MULTILINE)


class CosmosClient:
    def __init__(
        self,
        base_url: str | None = None,
        api_key: str | None = None,
        timeout: float = 120.0,
        *,
        temperature: float | None = 0.0,
        max_tokens: int = 4096,
        seed: int | None = 0,
        return_reasoning: bool = False,
    ):
        self._temperature = None if temperature is None else float(temperature)
        self._max_tokens = int(max_tokens)
        self._seed = None if seed is None else int(seed)
        self._return_reasoning = bool(return_reasoning)
        self._client = OpenAI(
            base_url=DEFAULT_BASE_URL if base_url is None else str(base_url),
            api_key="EMPTY" if api_key is None else str(api_key),
            timeout=float(timeout),
        )
        # Use the endpoint served model
        served_models = self.list_models()
        if not served_models:
            raise RuntimeError(
                f"No models served at {self._client.base_url}")
        self._model = served_models[0]

    def __call__(
        self,
        user_prompt: str,
        images: list | None = None,
        *,
        instructions: str | None = None,
        image_format: str = "png",
    ):
        """Send a prompt (and optional images) to the model; return its answer.

        images : list of uint8 (H, W, 3) RGB arrays, or None for a text-only
            call. With return_reasoning=True the answer is a
            {"content", "reasoning"} dict; otherwise it is the answer string.
        """
        image_parts = []
        multiple_images = images is not None and len(images) > 1
        if images:
            for i, image in enumerate(images):
                if multiple_images:
                    image_parts.append(
                        {"type": "text", "text": f"Image {i + 1}:"})
                image_parts.append({
                    "type": "image_url",
                    "image_url": {"url": self._encode_image(
                        image, image_format)},
                })

        # Text-first, then the image(s) gave better results during experimentation
        # An empty user prompt adds no text part (the request lives in the
        # instructions), so the user message carries only the image(s).
        text_parts = []
        if user_prompt:
            text_parts.append({"type": "text", "text": str(user_prompt)})
        user_message_content = text_parts + image_parts

        messages = []
        if instructions:
            messages.append({
                "role": "system",
                "content": str(instructions),
            })
        messages.append({"role": "user", "content": user_message_content})

        request_params = dict(
            model=self._model,
            messages=messages,
            max_tokens=self._max_tokens,
        )
        # temperature/seed are omitted (server default applies) when left None.
        if self._temperature is not None:
            request_params["temperature"] = self._temperature
        if self._seed is not None:
            request_params["seed"] = self._seed

        response = self._client.chat.completions.create(**request_params)
        raw_content = (response.choices[0].message.content or "").strip()

        # Clean the raw answer into JSON the MATLAB caller can jsondecode:
        # split off any reasoning trace, drop markdown fences, repair a
        # bracket-less record sequence.
        reasoning, content = self._split_think(raw_content)
        content = self._strip_markdown_fences(content)
        content = self._normalize_json_record_sequence(content)

        if self._return_reasoning:
            return {"content": content, "reasoning": reasoning}
        return content

    @property
    def model(self) -> str:
        """The served model id resolved at construction (read-only)."""
        return self._model

    def list_models(self) -> list:
        """Return the model ids the server currently serves (health check)."""
        return [m.id for m in self._client.models.list().data]

    @staticmethod
    def _encode_image(img_numpy: np.ndarray, image_format: str = "png") -> str:
        """Turn an image into a data URL the API can read inline.

        Compresses the RGB array to PNG or JPEG bytes, then base64-encodes
        those bytes into a "data:image/...;base64,..." string that carries
        the whole image in the request (no separate file or upload needed).

        img_numpy : uint8 RGB array of shape (H, W, 3); the caller (MATLAB
            wrapper) is responsible for passing uint8.
        image_format : "png" (default, lossless -- best for the synthetic
            scene) or "jpeg" (smaller -- better for real camera frames).
        """

        if not isinstance(img_numpy, np.ndarray):
            raise TypeError("img_numpy must be a numpy array")
        if img_numpy.dtype != np.uint8:
            raise ValueError(f"image must be uint8, got {img_numpy.dtype}")
        if img_numpy.ndim != 3 or img_numpy.shape[2] != 3:
            raise ValueError(f"image must be (H, W, 3), got {img_numpy.shape}")

        image = Image.fromarray(img_numpy)

        requested_format = image_format.lower()
        pil_format = "JPEG" if requested_format in ("jpg", "jpeg") else "PNG"
        image_type = "jpeg" if pil_format == "JPEG" else "png"

        buffer = io.BytesIO()
        if pil_format == "JPEG":
            image.save(buffer, format="JPEG", quality=90)
        else:
            image.save(buffer, format="PNG")

        encoded = base64.b64encode(buffer.getvalue()).decode("ascii")

        return f"data:image/{image_type};base64,{encoded}"

    @staticmethod
    def _split_think(text: str):
        """Separate a leading <think>...</think> block from the final answer.
        Returns (reasoning, answer). If no block is present, reasoning is ''."""
        if _THINK_END in text:
            head, _, tail = text.partition(_THINK_END)
            reasoning = head.replace("<think>", "").strip()
            return reasoning, tail.strip()
        return "", text

    @staticmethod
    def _strip_markdown_fences(text: str) -> str:
        """Remove surrounding ```lang ... ``` markdown fences, if present.
        The model often wraps JSON in a code fence even when asked for a raw
        string, which would break the caller's jsondecode; stripping here
        makes the answer safe to parse regardless of the prompt."""
        return _MARKDOWN_FENCE_RE.sub("", text).strip()

    @staticmethod
    def _normalize_json_record_sequence(text: str) -> str:
        """Repair a comma-separated JSON record sequence when unambiguous.

        Some model responses omit an array's opening bracket, occasionally
        retaining its closing bracket. Return the original text unless either
        it or the repaired array is valid JSON.

        For example, this malformed response:

            {"label":"red tee"},{"label":"blue cross"}]

        becomes:

            [{"label":"red tee"},{"label":"blue cross"}]
        """
        try:
            json.loads(text)
            return text
        except json.JSONDecodeError:
            pass

        sequence = text
        if not sequence.startswith("[") and sequence.endswith("]"):
            sequence = sequence[:-1].rstrip()

        candidate = f"[{sequence}]"
        try:
            json.loads(candidate)
        except json.JSONDecodeError:
            return text
        return candidate
