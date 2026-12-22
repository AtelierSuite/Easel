"""Train the four 2x subpixel predictors on synthetic, area-sampled artwork."""
from pathlib import Path

import numpy as np


def examples(rng, n):
    y, x = np.mgrid[-3:3, -3:3] + 0.5
    def sample(a, b):
        return rng.uniform(a, b, (n, 1, 1))

    angle = sample(0, np.pi)
    u = x * np.cos(angle) + y * np.sin(angle)
    v = y * np.cos(angle) - x * np.sin(angle)
    edge = u - sample(-2.5, 2.5)
    radius = sample(1, 8)
    pattern = rng.integers(0, 5, (n, 1, 1))
    distance = np.choose(pattern, [
        edge,
        abs(edge) - sample(.4, 2),
        np.hypot(edge + radius, v) - radius,
        np.maximum(edge, v - sample(-2, 2)),
        np.sin(edge * sample(.2, 1.7)) * sample(.4, 2),
    ])
    foreground = np.clip(.5 + distance * sample(.2, 2), 0, 1)
    pixels = np.clip(sample(0, 1) + foreground * sample(-1, 1) + sample(-.04, .04) * v, 0, 1)
    low = pixels.reshape(n, 3, 2, 3, 2).mean(axis=(2, 4)).reshape(n, 9)
    target = pixels[:, 2:4, 2:4].reshape(n, 4)
    return np.rint(low * 255), np.rint(target * 255)


def groups(p):
    gx = p[:, 2] + 2 * p[:, 5] + p[:, 8] - p[:, 0] - 2 * p[:, 3] - p[:, 6]
    gy = p[:, 6] + 2 * p[:, 7] + p[:, 8] - p[:, 0] - 2 * p[:, 1] - p[:, 2]
    angle = np.rint(np.arctan2(gy, gx) * 8 / np.pi).astype(int) % 8
    strength = abs(gx) + abs(gy)
    detail = abs(p[:, 4] * 4 - p[:, 1] - p[:, 3] - p[:, 5] - p[:, 7])
    return np.where(strength < 16, 24, angle + 8 * np.where(detail * 5 > strength, 2, strength >= 200))


def train():
    rng = np.random.default_rng(124)
    inputs = np.zeros((25, 8, 8))
    outputs = np.zeros((25, 8, 4))
    for _ in range(32):
        low, target = examples(rng, 16384)
        ids = groups(low)
        for i in range(25):
            p = low[ids == i]
            x = np.delete(p - p[:, 4:5], 4, axis=1)
            inputs[i] += np.einsum('ij,ik->jk', x, x)
            outputs[i] += np.einsum('ij,ik->jk', x, target[ids == i] - p[:, 4:5])
    weights = np.linalg.solve(inputs + 10000 * np.eye(8), outputs)
    weights = np.rint(weights * 4096).astype(int)
    return np.insert(weights, 4, 4096 - weights.sum(axis=1), axis=1)


def evaluate(weights):
    low, target = examples(np.random.default_rng(7801), 40000)
    predictions = np.einsum('ij,ijk->ik', low, weights[groups(low)]) / 4096
    neighbors = low[:, [0, 2, 6, 8]]
    adjacent = low[:, [1, 1, 7, 7]] + low[:, [3, 5, 3, 5]]
    bilinear = (low[:, 4:5] * 9 + adjacent * 3 + neighbors) / 16
    for name, result in [('Bilinear', bilinear), ('Learned', predictions)]:
        print(name, 'held-out RMSE', np.sqrt(np.mean((np.clip(np.rint(result), 0, 255) - target) ** 2)))


if __name__ == '__main__':
    model = train()
    evaluate(model)
    lines = ['extension SuperResolution {', '    static let weights: [Int] = [']
    for kernel in model:
        for subpixel in kernel.T:
            lines.append('        ' + ', '.join(map(str, subpixel)) + ',')
    lines.extend(['    ]', '}', ''])
    output = Path(__file__).resolve().parents[1] / 'Paintbrush/Rendering/UpscaleWeights.swift'
    output.write_text('\n'.join(lines))
