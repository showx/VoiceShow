#pragma once
#include <mlx/mlx.h>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

namespace qwen {
namespace mx = mlx::core;
using Weights = std::unordered_map<std::string, mx::array>;
using Cache = std::vector<std::pair<mx::array, mx::array>>;

mx::array linear(const Weights& w, const std::string& prefix, const mx::array& x);
mx::array transformer(const Weights& w, const mx::array& x, Cache& cache, bool predictor);
mx::array decode(const Weights& weights, const mx::array& codes);
}
