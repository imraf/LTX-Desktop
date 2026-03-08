"""Standard (non-distilled) video pipeline protocol definition."""

from __future__ import annotations

from typing import TYPE_CHECKING, ClassVar, Literal, Protocol

from api_types import ImageConditioningInput

if TYPE_CHECKING:
    import torch

DEFAULT_NUM_INFERENCE_STEPS = 30


class StandardVideoPipeline(Protocol):
    pipeline_kind: ClassVar[Literal["standard"]]

    @staticmethod
    def create(
        checkpoint_path: str,
        gemma_root: str | None,
        device: "torch.device",
    ) -> "StandardVideoPipeline": ...

    def generate(
        self,
        prompt: str,
        negative_prompt: str,
        seed: int,
        height: int,
        width: int,
        num_frames: int,
        frame_rate: float,
        num_inference_steps: int,
        images: list[ImageConditioningInput],
        output_path: str,
    ) -> None: ...

    def compile_transformer(self) -> None: ...

    def warmup(self, output_path: str) -> None: ...
