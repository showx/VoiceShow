// Qwen3-TTS 0.6B 4-bit, non-streaming. Derived from the mlx-audio 0.6.4
// generation procedure (MIT, see NOTICES.md). No Python bridge or subprocess.
#include "Inference.h"
#include "Qwen.hpp"
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <stdexcept>

namespace qwen {
using mx::array;
using Clock = std::chrono::steady_clock;
using IDs = std::vector<int32_t>;

static double elapsed(Clock::time_point start) {
    return std::chrono::duration<double>(Clock::now() - start).count();
}

static array last(const array& x) {
    return mx::slice(x, {0, x.shape(1) - 1, 0}, x.shape());
}

// Keep the 15 dependent acoustic predictions on the GPU. Only the first
// codebook has a stop token and a repetition penalty.
static array sample(const array& logits, const IDs* history = nullptr) {
    auto scores = mx::reshape(mx::astype(logits, mx::float32), {-1});
    constexpr int eos = 2150;
    if (history) {
        scores = mx::concatenate({mx::slice(scores, {0}, {2048}),
                                  mx::slice(scores, {eos}, {eos + 1})});
        if (!history->empty()) {
            int n = std::min<int>(64, history->size());
            auto indices = array(history->end() - n, {n});
            auto recent = mx::take(scores, indices, 0);
            auto penalized = mx::where(recent < 0, recent * 1.05f, recent / 1.05f);
            scores = mx::put_along_axis(scores, indices, penalized, 0);
        }
    }
    const int k = 50;
    int size = scores.shape(0);
    auto top = mx::slice(mx::argpartition(scores, size - k), {size - k}, {size});
    auto choice = mx::random::categorical(mx::take(scores, top, 0) / 0.9f);
    auto token = mx::astype(mx::take(top, choice, 0), mx::int32);
    if (history) token = mx::where(token == 2048, array(eos), token);
    return mx::reshape(token, {1, 1});
}

static array speechCodes(const Weights& w, const int32_t* ids, int count, int speaker, int language, int limit) {
    // Non-streaming prompt: assistant role, language or dialect prefix, optional
    // preset speaker, script including text EOS, then the first audio BOS.
    IDs codec{2154, 2156, language, 2157};
    if (speaker >= 0) codec.push_back(speaker);
    codec.push_back(2148);
    IDs text{151644, 77091, 198};
    text.insert(text.end(), codec.size() - 1, 151671);
    text.push_back(151672);
    text.insert(text.end(), ids, ids + count);
    text.insert(text.end(), {151673, 151671});
    codec.insert(codec.end(), count + 1, 2148);
    codec.push_back(2149);

    auto embed = [](const array& weights, const IDs& tokens) {
        return mx::take(weights, array(tokens.begin(), {1, int(tokens.size())}), 0);
    };
    const auto& table = w.at("talker.model.codec_embedding.weight");
    auto t = embed(w.at("talker.model.text_embedding.weight"), text);
    auto h = linear(w, "talker.text_projection.linear_fc1", t);
    auto projected = linear(w, "talker.text_projection.linear_fc2", h * mx::sigmoid(h));
    auto textPad = last(projected);
    auto input = projected + mx::pad(embed(table, codec), {{0, 0}, {3, 0}, {0, 0}});

    Cache talkCache;
    IDs history;
    std::vector<array> frames;
    for (int frame = 0; frame <= limit; ++frame) {
        auto hidden = last(transformer(w, input, talkCache, false));
        auto first = sample(linear(w, "talker.codec_head", hidden), &history);
        int token = first.item<int>();
        if (token == 2150) {
            if (frames.empty()) throw std::runtime_error("Empty utterance");
            return mx::stack(frames, 2);
        }
        if (frame == limit) throw std::runtime_error("No end token within the audio limit. Try a shorter sentence.");
        history.push_back(token);
        Cache acousticCache;
        std::vector<array> codes{first};
        auto sum = mx::take(table, first, 0);
        auto acoustic = mx::concatenate({hidden, sum}, 1);
        for (int group = 0; group < 15; ++group) {
            auto state = last(transformer(w, acoustic, acousticCache, true));
            auto index = std::to_string(group);
            auto code = sample(linear(w, "talker.code_predictor.lm_head." + index, state));
            codes.push_back(code);
            acoustic = mx::take(w.at("talker.code_predictor.model.codec_embedding." + index + ".weight"), code, 0);
            sum = sum + acoustic;
        }
        input = textPad + sum;
        frames.push_back(mx::concatenate(codes, 1));
        mx::eval(input, frames.back());
    }
    throw std::runtime_error("Unexpected generation state");
}

static Weights load(const std::string& path, const std::string& prefix) {
    auto weights = mx::load_safetensors(path).first;
    std::erase_if(weights, [&](const auto& e) { return !e.first.starts_with(prefix); });
    std::vector<array> values;
    for (const auto& [name, value] : weights) values.push_back(value);
    if (values.empty()) throw std::runtime_error("Missing weights for " + prefix);
    mx::eval(values);
    return weights;
}
} // namespace qwen

int qwen_render(const char *resources, const int32_t *ids, int32_t count,
                int32_t speaker, int32_t language, uint32_t seed, float *pcm, int32_t capacity,
                InferenceStats *stats, char *error, size_t errorSize) {
    using namespace qwen;
    try {
        const std::string root(resources);
        auto start = Clock::now();
        if (count <= 0 || count > 256 || speaker < -1 || speaker >= 3072 || language < 2048 || language >= 2148 ||
            std::any_of(ids, ids + count, [](int n) { return n < 0 || n >= 151936; }))
            throw std::invalid_argument("Invalid input tokens");
        static const bool ready = [&] {
            mx::metal::set_metallib_path(root + "/mlx.metallib");
            if (!mx::metal::is_available()) throw std::runtime_error("Metal is unavailable");
            mx::set_cache_limit(256UL << 20);
            return true;
        }();
        (void)ready;
        mx::set_default_device(mx::Device::gpu);
        mx::reset_peak_memory();
        mx::random::seed(seed);
        // CustomVoice keeps only the immutable checkpoint in memory. Each call
        // gets new KV caches and its own random seed, including A → B → A.
        struct Model { Weights talker, decoder; };
        static Model resident;
        Model transient;
        auto& model = speaker < 0 ? transient : resident;
        stats->reusedWeights = !model.talker.empty();
        if (!stats->reusedWeights) {
            model = {load(root + "/model/model.safetensors", "talker."),
                     load(root + "/model/speech_tokenizer/model.safetensors", "decoder.")};
        }
        stats->loadSeconds = elapsed(start);
        start = Clock::now();
        auto codes = speechCodes(model.talker, ids, count, speaker, language, capacity / 1920);
        mx::eval(codes);
        transient.talker.clear();
        stats->talkSeconds = elapsed(start);
        start = Clock::now();
        auto samples = mx::contiguous(mx::astype(decode(model.decoder, codes), mx::float32));
        mx::eval(samples);
        if (samples.size() != size_t(codes.shape(2)) * 1920 || samples.size() > size_t(capacity))
            throw std::runtime_error("Unexpected decoded sample count");
        std::copy_n(samples.data<float>(), samples.size(), pcm);
        stats->samples = int32_t(samples.size());
        stats->peakBytes = mx::get_peak_memory();
        stats->decodeSeconds = elapsed(start);
        return 0;
    } catch (const std::exception& exc) {
        std::snprintf(error, errorSize, "%s", exc.what());
        return 1;
    }
}
