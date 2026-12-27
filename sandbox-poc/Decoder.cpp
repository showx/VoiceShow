// Qwen3-TTS 12 Hz tokenizer decoder. Reference: mlx-audio 0.6.4
// (c) 2025 Prince Canuma and contributors, MIT.
#include "Qwen.hpp"
#include <mlx/fast.h>
#include <mlx/ops.h>
#include <mlx/transforms.h>
#include <algorithm>
#include <cmath>
#include <stdexcept>

namespace qwen {
namespace {
using mx::array;
using std::string;

// All convolutions run in [batch, time, channels]. The checkpoint stores
// ordinary kernels as [out, in, width] and transposed ones as [in, out, width].
struct Decoder {
    const Weights& weights;

    const array& get(const string& name) const {
        auto it = weights.find("decoder." + name);
        if (it == weights.end()) throw std::runtime_error("Missing decoder tensor: " + name);
        return it->second;
    }

    array conv(const array& x, const string& name, int dilation = 1, int groups = 1) const {
        auto kernel = mx::transpose(get(name + ".conv.weight"), {0, 2, 1});
        int left = (kernel.shape(1) - 1) * dilation;
        auto padded = left ? mx::pad(x, {{0, 0}, {left, 0}, {0, 0}}) : x;
        return mx::conv1d(padded, kernel, 1, 0, dilation, groups) + get(name + ".conv.bias");
    }

    array upsample(const array& x, const string& name, int stride) const {
        auto kernel = mx::transpose(get(name + ".conv.weight"), {1, 2, 0});
        auto y = mx::conv_transpose1d(x, kernel, stride);
        // Retain exactly stride output steps per input step (causal right trim).
        return mx::slice(y, {0, 0, 0}, {1, x.shape(1) * stride, y.shape(2)}) +
            get(name + ".conv.bias");
    }

    array linear(const array& x, const string& name, bool bias = false) const {
        auto y = mx::matmul(x, mx::transpose(get(name + ".weight")));
        return bias ? y + get(name + ".bias") : y;
    }

    // The semantic stream and the sum of 15 acoustic streams use separate
    // output projections. Normalize only the selected rows of each codebook.
    array dequantize(const array& codes, const string& name, int start, int count) const {
        auto x = mx::zeros({1, codes.shape(2), 256}, mx::float32);
        for (int i = 0; i < count; ++i) {
            auto book = name + ".vq.layers." + std::to_string(i) + "._codebook.";
            auto indices = mx::take(codes, start + i, 1);
            auto sums = mx::take(get(book + "embedding_sum"), indices, 0);
            auto usage = mx::take(get(book + "cluster_usage"), indices, 0);
            x = x + sums / mx::expand_dims(mx::maximum(usage, array(1e-5f)), -1);
        }
        return mx::conv1d(x, mx::transpose(get(name + ".output_proj.weight"), {0, 2, 1}));
    }

    array transformer(const array& input) const {
        auto x = linear(input, "pre_transformer.input_proj", true);
        const int frames = x.shape(1);
        for (int i = 0; i < 8; ++i) {
            auto layer = "pre_transformer.layers." + std::to_string(i) + ".";
            auto normalized = mx::fast::rms_norm(x, get(layer + "input_layernorm.weight"), 1e-5f);
            auto project = [&](const string& key) {
                auto y = linear(normalized, layer + "self_attn." + key + "_proj");
                return mx::swapaxes(mx::reshape(y, {1, frames, 16, 64}), 1, 2);
            };
            auto q = mx::fast::rope(project("q"), 64, false, 10000.f, 1.f, 0);
            auto k = mx::fast::rope(project("k"), 64, false, 10000.f, 1.f, 0);
            auto attention = mx::fast::scaled_dot_product_attention(q, k, project("v"), 0.125f, "causal");
            auto context = mx::reshape(mx::swapaxes(attention, 1, 2), {1, frames, 1024});
            x = x + linear(context, layer + "self_attn.o_proj") * get(layer + "self_attn_layer_scale.scale");

            auto h = mx::fast::rms_norm(x, get(layer + "post_attention_layernorm.weight"), 1e-5f);
            auto gate = linear(h, layer + "mlp.gate_proj");
            auto gated = gate * mx::sigmoid(gate) * linear(h, layer + "mlp.up_proj");
            x = x + linear(gated, layer + "mlp.down_proj") * get(layer + "mlp_layer_scale.scale");
        }
        auto y = mx::fast::rms_norm(x, get("pre_transformer.norm.weight"), 1e-5f);
        return linear(y, "pre_transformer.output_proj", true);
    }

    array convNext(const array& x, const string& name) const {
        auto y = conv(x, name + ".dwconv", 1, x.shape(2));
        y = mx::fast::layer_norm(y, get(name + ".norm.weight"), get(name + ".norm.bias"), 1e-6f);
        y = linear(y, name + ".pwconv1", true);
        y = y * (1.f + mx::erf(y / std::sqrt(2.f))) * 0.5f;
        return x + get(name + ".gamma") * linear(y, name + ".pwconv2", true);
    }

    array snake(const array& x, const string& name) const {
        auto sine = mx::sin(x * mx::exp(get(name + ".alpha")));
        return x + mx::square(sine) / (mx::exp(get(name + ".beta")) + 1e-9f);
    }

    array chunk(const array& codes) const {
        auto hidden = dequantize(codes, "quantizer.rvq_first", 0, 1) +
            dequantize(codes, "quantizer.rvq_rest", 1, 15);
        auto x = transformer(conv(hidden, "pre_conv"));
        for (int i = 0; i < 2; ++i) {
            auto name = "upsample." + std::to_string(i);
            x = convNext(upsample(x, name + ".0", 2), name + ".1");
        }

        x = conv(x, "decoder.0");
        int block = 1;
        for (int stride : {8, 5, 4, 3}) {
            auto name = "decoder." + std::to_string(block++) + ".block.";
            x = upsample(snake(x, name + "0"), name + "1", stride);
            int unit = 2;
            for (int dilation : {1, 3, 9}) {
                auto prefix = name + std::to_string(unit++) + ".";
                auto y = conv(snake(x, prefix + "act1"), prefix + "conv1", dilation);
                x = x + conv(snake(y, prefix + "act2"), prefix + "conv2");
                // Finish the large upsampled intermediates before building the next unit.
                mx::eval(x);
            }
        }
        auto samples = conv(snake(x, "decoder.5"), "decoder.6");
        return mx::clip(mx::reshape(samples, {-1}), array(-1.f), array(1.f));
    }
};
} // namespace

array decode(const Weights& weights, const array& codes) {
    if (codes.ndim() != 3 || codes.shape(0) != 1 || codes.shape(1) != 16 ||
        codes.shape(2) < 1 || codes.dtype() != mx::int32)
        throw std::invalid_argument("Expected int32 speech codes [1,16,T] with T > 0");
    if (mx::min(codes).item<int>() < 0 || mx::max(codes).item<int>() >= 2048)
        throw std::invalid_argument("Speech code outside [0, 2047]");

    // Keep inference memory bounded using the same overlap as the MLX reference.
    constexpr int chunkFrames = 300, contextFrames = 25, samplesPerFrame = 1920;
    Decoder decoder{weights};
    std::vector<array> chunks;
    for (int start = 0; start < codes.shape(2); start += chunkFrames) {
        int context = std::min(start, contextFrames);
        int end = std::min(start + chunkFrames, codes.shape(2));
        auto part = mx::slice(codes, {0, 0, start - context}, {1, 16, end});
        auto audio = decoder.chunk(part);
        auto trimmed = mx::slice(audio, {context * samplesPerFrame}, {audio.shape(0)});
        mx::eval(trimmed);
        chunks.push_back(trimmed);
    }
    return chunks.size() == 1 ? chunks.front() : mx::concatenate(chunks, 0);
}
} // namespace qwen
