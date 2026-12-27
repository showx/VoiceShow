#include "Qwen.hpp"

#include <cmath>
#include <stdexcept>

namespace qwen {

// Qwen3-TTS 0.6B, MLX 4-bit affine checkpoints. The quantizer's per-group
// offsets (.biases) are distinct from the linear layer's output bias (.bias).
mx::array linear(const Weights& w, const std::string& prefix, const mx::array& x) {
    const auto& weight = w.at(prefix + ".weight");
    const auto scales = w.find(prefix + ".scales");
    auto y = scales == w.end()
        ? mx::matmul(x, mx::matrix_transpose(weight))
        : mx::quantized_matmul(x, weight, scales->second, w.at(prefix + ".biases"), true, 64, 4);
    if (const auto bias = w.find(prefix + ".bias"); bias != w.end()) {
        y = y + bias->second;
    }
    return y;
}

mx::array transformer(const Weights& w, const mx::array& x, Cache& cache, bool predictor) {
    constexpr int headDim = 128;
    constexpr float epsilon = 1e-6f;
    const std::string model = predictor ? "talker.code_predictor.model" : "talker.model";
    const int layers = predictor ? 5 : 28;
    const bool prefill = cache.empty();
    if (!prefill && cache.size() != static_cast<std::size_t>(layers)) {
        throw std::invalid_argument("Wrong KV cache for " + model);
    }
    const int offset = prefill ? 0 : cache.front().first.shape(2);
    const int batch = x.shape(0), length = x.shape(1);
    cache.reserve(layers);
    auto hidden = x;
    for (int i = 0; i < layers; ++i) {
        const auto layer = model + ".layers." + std::to_string(i);
        const auto attn = layer + ".self_attn.";
        const auto input = mx::fast::rms_norm(hidden, w.at(layer + ".input_layernorm.weight"), epsilon);
        auto project = [&](const std::string& name, int heads) {
            auto values = linear(w, attn + name + "_proj", input);
            return mx::reshape(values, {batch, length, heads, headDim});
        };
        auto normalizedRoPE = [&](const std::string& name, int heads) {
            auto values = mx::fast::rms_norm(project(name, heads), w.at(attn + name + "_norm.weight"), epsilon);
            // All three MRoPE position streams coincide for this 1D input.
            return mx::fast::rope(mx::swapaxes(values, 1, 2), headDim, false, 1e6f, 1.f, offset);
        };
        auto q = normalizedRoPE("q", 16);
        auto k = normalizedRoPE("k", 8);
        auto v = mx::swapaxes(project("v", 8), 1, 2);
        if (prefill) {
            cache.emplace_back(k, v);
        } else {
            k = mx::concatenate({cache[i].first, k}, 2);
            v = mx::concatenate({cache[i].second, v}, 2);
            cache[i] = {k, v};
        }
        auto context = mx::fast::scaled_dot_product_attention(
            q, k, v, 1.f / std::sqrt(float(headDim)), length > 1 ? "causal" : "");
        auto merged = mx::reshape(mx::swapaxes(context, 1, 2), {batch, length, -1});
        hidden = hidden + linear(w, attn + "o_proj", merged);

        const auto mlp = layer + ".mlp.";
        auto norm = mx::fast::rms_norm(hidden, w.at(layer + ".post_attention_layernorm.weight"), epsilon);
        auto gate = linear(w, mlp + "gate_proj", norm);
        auto up = linear(w, mlp + "up_proj", norm);
        hidden = hidden + linear(w, mlp + "down_proj", gate * mx::sigmoid(gate) * up);
    }
    return mx::fast::rms_norm(hidden, w.at(model + ".norm.weight"), epsilon);
}

} // namespace qwen
