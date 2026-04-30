#!/usr/bin/env python3
from dataclasses import dataclass
from pathlib import Path
import argparse

import numpy as np
from PIL import Image


MAX_DEPTH = 8
COMPRESSION_THRESHOLD = 20
MIN_REGION_SIZE = 2


@dataclass
class QuadNode:
    x: int
    y: int
    size: int
    level: int
    mean_color: np.ndarray
    children: list["QuadNode"]


def load_square_image(image_path: Path) -> np.ndarray:
    image = Image.open(image_path).convert("RGB")
    width, height = image.size
    side = min(width, height)
    left = (width - side) // 2
    top = (height - side) // 2
    square = image.crop((left, top, left + side, top + side))
    power = 2 ** int(np.log2(side))
    square = square.resize((power, power), Image.LANCZOS)
    square_path = image_path.with_stem(image_path.stem + "_square").with_suffix(".png")
    square.save(square_path)
    return np.array(square)


def region_error(region: np.ndarray, mean_color: np.ndarray) -> float:
    return float(np.abs(region - mean_color).max())


def build_quadtree(
    image: np.ndarray, x: int, y: int, size: int, level: int,
    max_depth: int, threshold: float, min_size: int,
) -> QuadNode:
    region = image[y : y + size, x : x + size]
    mean_color = region.mean(axis=(0, 1))
    should_stop = (
        level >= max_depth
        or size <= min_size
        or region_error(region, mean_color) <= threshold
    )
    if should_stop:
        return QuadNode(x=x, y=y, size=size, level=level, mean_color=mean_color, children=[])
    half = size // 2
    children = [
        build_quadtree(image, x,        y,        half, level + 1, max_depth, threshold, min_size),
        build_quadtree(image, x + half, y,        half, level + 1, max_depth, threshold, min_size),
        build_quadtree(image, x,        y + half, half, level + 1, max_depth, threshold, min_size),
        build_quadtree(image, x + half, y + half, half, level + 1, max_depth, threshold, min_size),
    ]
    return QuadNode(x=x, y=y, size=size, level=level, mean_color=mean_color, children=children)


def collect_leaves(node: QuadNode, leaves: list[QuadNode]) -> None:
    if not node.children:
        leaves.append(node)
    else:
        for child in node.children:
            collect_leaves(child, leaves)


def render_compressed(leaves: list[QuadNode], size: int) -> np.ndarray:
    canvas = np.zeros((size, size, 3), dtype=np.uint8)
    for node in leaves:
        canvas[node.y : node.y + node.size, node.x : node.x + node.size] = node.mean_color.astype(np.uint8)
    return canvas


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Compress an image using a quadtree algorithm.")
    parser.add_argument("image", type=Path, help="Path to the input image file")
    parser.add_argument(
        "-o", "--output", type=Path, default=None,
        help="Path for the output compressed image (default: <input>_compressed.png)",
    )
    parser.add_argument(
        "--max-depth", type=int, default=MAX_DEPTH,
        help=f"Maximum quadtree depth (default: {MAX_DEPTH})",
    )
    parser.add_argument(
        "--threshold", type=float, default=COMPRESSION_THRESHOLD,
        help=f"Max per-channel error before splitting stops (default: {COMPRESSION_THRESHOLD})",
    )
    parser.add_argument(
        "--min-size", type=int, default=MIN_REGION_SIZE,
        help=f"Minimum region side length in pixels (default: {MIN_REGION_SIZE})",
    )
    return parser.parse_args()


if __name__ == "__main__":
    args = parse_args()

    if not args.image.exists():
        raise FileNotFoundError(f"Image not found: {args.image}")

    output_path = args.output or args.image.with_stem(args.image.stem + "_compressed").with_suffix(".png")

    image_array = load_square_image(args.image)
    tree = build_quadtree(
        image_array, x=0, y=0, size=image_array.shape[0], level=0,
        max_depth=args.max_depth, threshold=args.threshold, min_size=args.min_size,
    )
    leaves: list[QuadNode] = []
    collect_leaves(tree, leaves)
    compressed = render_compressed(leaves, image_array.shape[0])
    Image.fromarray(compressed).save(output_path)
    print(f"Saved compressed image to {output_path} ({len(leaves)} leaf nodes)")
