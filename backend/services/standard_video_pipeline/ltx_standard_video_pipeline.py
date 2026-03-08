"""LTX standard (non-distilled) video pipeline wrapper.

Wraps ``TI2VidOneStagePipeline`` which uses the full LTX2Scheduler with a
configurable number of inference steps instead of the fixed distilled sigma schedule.
The same checkpoint file is reused — no additional model download is needed.
"""

from __future__ import annotations

import os
from collections.abc import Iterator
from typing import Final, cast

import torch

from api_types import ImageConditioningInput
from services.ltx_pipeline_common import (
    default_guiders,
    encode_video_output,
    video_chunks_number,
    default_tiling_config,
)
from services.standard_video_pipeline.standard_video_pipeline import (
    DEFAULT_NUM_INFERENCE_STEPS,
)
from services.services_utils import device_supports_fp8


class LTXStandardVideoPipeline:
    pipeline_kind: Final = "standard"

    @staticmethod
    def create(
        checkpoint_path: str,
        gemma_root: str | None,
        device: torch.device,
    ) -> "LTXStandardVideoPipeline":
        return LTXStandardVideoPipeline(
            checkpoint_path=checkpoint_path,
            gemma_root=gemma_root,
            device=device,
        )

    def __init__(
        self,
        checkpoint_path: str,
        gemma_root: str | None,
        device: torch.device,
    ) -> None:
        from ltx_core.quantization import QuantizationPolicy
        from ltx_pipelines.ti2vid_one_stage import TI2VidOneStagePipeline

        self.pipeline = TI2VidOneStagePipeline(
            checkpoint_path=checkpoint_path,
            gemma_root=cast(str, gemma_root),
            loras=[],
            device=device,
            quantization=QuantizationPolicy.fp8_cast()
            if device_supports_fp8(device)
            else None,
        )

    @torch.inference_mode()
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
    ) -> None:
        from ltx_pipelines.utils.args import ImageConditioningInput as _LtxImageInput

        video_guider, audio_guider = default_guiders()
        tiling_config = default_tiling_config()

        video: torch.Tensor | Iterator[torch.Tensor]
        video, audio = self.pipeline(
            prompt=prompt,
            negative_prompt=negative_prompt,
            seed=seed,
            height=height,
            width=width,
            num_frames=num_frames,
            frame_rate=frame_rate,
            num_inference_steps=num_inference_steps,
            video_guider_params=video_guider,
            audio_guider_params=audio_guider,
            images=[
                _LtxImageInput(img.path, img.frame_idx, img.strength) for img in images
            ],
        )
        chunks = video_chunks_number(num_frames, tiling_config)
        encode_video_output(
            video=video,
            audio=audio,
            fps=int(frame_rate),
            output_path=output_path,
            video_chunks_number_value=chunks,
        )

    @torch.inference_mode()
    def warmup(self, output_path: str) -> None:
        warmup_frames = 9
        video_guider, audio_guider = default_guiders()
        tiling_config = default_tiling_config()

        try:
            video: torch.Tensor | Iterator[torch.Tensor]

            video, audio = self.pipeline(
                prompt="test warmup",
                negative_prompt="",
                seed=42,
                height=256,
                width=384,
                num_frames=warmup_frames,
                frame_rate=8,
                num_inference_steps=DEFAULT_NUM_INFERENCE_STEPS,
                video_guider_params=video_guider,
                audio_guider_params=audio_guider,
                images=[],
            )
            chunks = video_chunks_number(warmup_frames, tiling_config)
            encode_video_output(
                video=video,
                audio=audio,
                fps=8,
                output_path=output_path,
                video_chunks_number_value=chunks,
            )
        finally:
            if os.path.exists(output_path):
                os.unlink(output_path)

    def compile_transformer(self) -> None:
        transformer = self.pipeline.model_ledger.transformer()
        compiled = cast(
            torch.nn.Module,
            torch.compile(transformer, mode="reduce-overhead", fullgraph=False),  # type: ignore[reportUnknownMemberType]
        )
        setattr(self.pipeline.model_ledger, "transformer", lambda: compiled)
