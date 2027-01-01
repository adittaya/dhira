"""Public provider descriptors used by the admin model catalog.

These are non-secret defaults only: display names, public API base URLs and
starter model IDs. Owner API keys are never stored here. Live `/models`
discovery replaces or extends the starter list from the provider itself.
"""
from __future__ import annotations

from dataclasses import dataclass, field


@dataclass(frozen=True, slots=True)
class ProviderPreset:
    provider: str
    display_name: str
    protocol: str  # openai | anthropic | gemini
    base_url: str = ""
    description: str = ""
    models: tuple[str, ...] = ()
    requires_key: bool = True
    default_config: dict = field(default_factory=dict)


# OpenAI-compatible presets use the same Chat Completions adapter as NVIDIA NIM.
# Native Anthropic Messages and Google Gemini protocols are implemented too.
PRESETS: tuple[ProviderPreset, ...] = (
    ProviderPreset(
        "nvidia", "NVIDIA NIM", "openai", "https://integrate.api.nvidia.com/v1",
        "NVIDIA Inference Microservices (OpenAI-compatible).",
        ("meta/llama-3.3-70b-instruct", "meta/llama-3.1-405b-instruct",
         "meta/llama-3.1-70b-instruct", "qwen/qwen3-235b-a22b",
         "deepseek-ai/deepseek-r1"),
    ),
    ProviderPreset(
        "openai", "OpenAI", "openai", "https://api.openai.com/v1",
        "GPT models through the OpenAI Chat Completions API.",
        ("gpt-4.1", "gpt-4.1-mini", "gpt-4o", "gpt-4o-mini", "o3-mini"),
    ),
    ProviderPreset(
        "anthropic", "Anthropic", "anthropic", "https://api.anthropic.com/v1",
        "Claude models through the native Messages API.",
        ("claude-sonnet-4-5", "claude-opus-4-1", "claude-3-7-sonnet-latest",
         "claude-3-5-haiku-latest"),
    ),
    ProviderPreset(
        "google", "Google Gemini", "gemini", "https://generativelanguage.googleapis.com/v1beta",
        "Gemini models through Google AI Studio.",
        ("gemini-2.5-pro", "gemini-2.5-flash", "gemini-2.0-flash", "gemini-1.5-pro"),
    ),
    ProviderPreset(
        "groq", "Groq", "openai", "https://api.groq.com/openai/v1",
        "Fast open-model inference (OpenAI-compatible).",
        ("llama-3.3-70b-versatile", "llama-3.1-8b-instant", "gemma2-9b-it"),
    ),
    ProviderPreset(
        "mistral", "Mistral AI", "openai", "https://api.mistral.ai/v1",
        "Mistral, Codestral and Magistral models.",
        ("mistral-large-latest", "mistral-small-latest", "codestral-latest"),
    ),
    ProviderPreset(
        "deepseek", "DeepSeek", "openai", "https://api.deepseek.com/v1",
        "DeepSeek chat and reasoning models.",
        ("deepseek-chat", "deepseek-reasoner"),
    ),
    ProviderPreset(
        "xai", "xAI", "openai", "https://api.x.ai/v1",
        "Grok models through the xAI OpenAI-compatible API.",
        ("grok-4", "grok-3", "grok-3-mini"),
    ),
    ProviderPreset(
        "together", "Together AI", "openai", "https://api.together.xyz/v1",
        "Hosted open models (OpenAI-compatible).",
        ("meta-llama/Llama-3.3-70B-Instruct-Turbo", "Qwen/Qwen2.5-72B-Instruct-Turbo",
         "deepseek-ai/DeepSeek-R1"),
    ),
    ProviderPreset(
        "fireworks", "Fireworks AI", "openai", "https://api.fireworks.ai/inference/v1",
        "Low-latency hosted open models.",
        ("accounts/fireworks/models/llama-v3p3-70b-instruct",
         "accounts/fireworks/models/qwen2p5-72b-instruct",
         "accounts/fireworks/models/deepseek-r1"),
    ),
    ProviderPreset(
        "openrouter", "OpenRouter", "openai", "https://openrouter.ai/api/v1",
        "One endpoint for many hosted models.",
        ("openai/gpt-4o", "anthropic/claude-3.7-sonnet",
         "google/gemini-2.5-pro-preview", "meta-llama/llama-3.3-70b-instruct"),
    ),
    ProviderPreset(
        "cerebras", "Cerebras", "openai", "https://api.cerebras.ai/v1",
        "Fast inference on Cerebras hardware.",
        ("llama3.3-70b", "llama-3.1-8b", "qwen-3-235b-a22b"),
    ),
    ProviderPreset(
        "cohere", "Cohere", "openai", "https://api.cohere.com/v2",
        "Command models through Cohere's OpenAI-compatible v2 API.",
        ("command-a-03-2025", "command-r-plus", "command-r"),
    ),
    ProviderPreset(
        "huggingface", "Hugging Face Router", "openai", "https://router.huggingface.co/v1",
        "Serverless inference through the Hugging Face router.",
        ("meta-llama/Llama-3.3-70B-Instruct", "deepseek-ai/DeepSeek-R1",
         "Qwen/Qwen2.5-72B-Instruct"),
    ),
    ProviderPreset(
        "perplexity", "Perplexity", "openai", "https://api.perplexity.ai",
        "Sonar models with cited web answers.",
        ("sonar-pro", "sonar", "llama-3.1-sonar-large-128k-online"),
    ),
    ProviderPreset(
        "sambanova", "SambaNova", "openai", "https://api.sambanova.ai/v1",
        "Hosted open models on SambaNova hardware.",
        ("Meta-Llama-3.3-70B-Instruct", "Meta-Llama-3.1-8B-Instruct",
         "Qwen2.5-72B-Instruct"),
    ),
    ProviderPreset(
        "azure_openai", "Azure OpenAI", "openai", "",
        "Set your resource deployment URL and API version.",
        requires_key=True,
        default_config={"api_version": "2024-10-21"},
    ),
    ProviderPreset(
        "ollama", "Ollama (local)", "openai", "http://localhost:11434/v1",
        "Local models; add localhost to MCP_EGRESS_ALLOWLIST when needed.",
        ("llama3.3", "qwen2.5", "deepseek-r1"),
        requires_key=False,
    ),
    ProviderPreset(
        "lmstudio", "LM Studio (local)", "openai", "http://localhost:1234/v1",
        "Local OpenAI-compatible server.",
        requires_key=False,
    ),
    ProviderPreset(
        "vllm", "vLLM / self-hosted", "openai", "",
        "Any self-hosted OpenAI-compatible inference server.",
        requires_key=False,
    ),
    ProviderPreset(
        "custom", "Custom provider", "openai", "",
        "Bring any OpenAI-compatible, Anthropic Messages or Gemini endpoint.",
        requires_key=False,
    ),
)

PRESET_BY_PROVIDER = {preset.provider: preset for preset in PRESETS}
LOCAL_PROVIDERS = frozenset({"ollama", "lmstudio", "vllm", "custom"})


def preset_for(provider: str) -> ProviderPreset | None:
    return PRESET_BY_PROVIDER.get(provider.strip().lower())
