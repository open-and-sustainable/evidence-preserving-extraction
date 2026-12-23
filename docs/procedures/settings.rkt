#lang sciencelogo
to select-families
  about "Use one deployment per candidate family at 16K. Check shared ancestry before interpreting agreement."
[
  output [
    "gemma4:31b-it-q8_0" "qwen3.8:27b-q8_0"
    "ministral-3:8b-instruct-2512-q8_0" "granite4.1:8b-q8_0"
    "llama3.1:8b-instruct-q8_0" "olmo-3:7b-instruct-q8_0"
    "glm4:9b-chat-q8_0" "phi4:14b-q8_0"
    "falcon3:7b-instruct-q8_0" "exaone3.5:7.8b-instruct-q8_0"
    "internlm2:7b-chat-v2.5-q8_0" "nemotron-3-nano:4b-q8_0"
    "lfm2.5:8b-a1b-q8_0" "gpt-oss:20b" "command-r:35b-08-2024-q4_K_M"
    "hf.co/ggml-org/SmolLM3-3B-GGUF:Q8_0"
    "hf.co/openbmb/MiniCPM4-8B-GGUF:Q4_K_M"
    "hf.co/mradermacher/ERNIE-4.5-21B-A3B-Thinking-GGUF:Q4_K_M"
  ]
]

to group-checkpoints
  about "Group 21 checkpoints by the weight formats available for each release."
[
  output [
    endpoints = [
      "gemma4:12b-it" "gemma4:31b-it"
      "qwen3.5:4b" "qwen3.5:9b" "qwen3.5:27b" "qwen3.8:27b"
      "ministral-3:3b-instruct-2512" "ministral-3:8b-instruct-2512"
      "ministral-3:14b-instruct-2512"
      "falcon3:3b-instruct" "falcon3:7b-instruct" "falcon3:10b-instruct"
      "exaone3.5:2.4b-instruct" "exaone3.5:7.8b-instruct" "exaone3.5:32b-instruct"
    ]
    five-formats = [
      "granite4.1:3b" "granite4.1:8b" "granite4.1:30b"
      "internlm2:1.8b-chat-v2.5" "internlm2:7b-chat-v2.5" "internlm2:20b-chat-v2.5"
    ]
    longer-windows = [
      "gemma4:31b-it" "qwen3.8:27b" "ministral-3:8b-instruct-2512" "granite4.1:8b"
    ]
  ]
]

to cross-settings :groups
  about "Use every available format at 16K. Extend four checkpoints to 32K, 48K and 64K."
[
  settings = []
  for each series in [:groups.endpoints :groups.five-formats] [
    for each checkpoint in series [
      formats = ["Q4_K_M" "Q8_0"]
      if checkpoint in :groups.five-formats [
        formats = ["Q3_K_M" "Q4_K_M" "Q5_K_M" "Q6_K" "Q8_0"]
      ]
      windows = [16384]
      if checkpoint in :groups.longer-windows [
        windows = [16384 32768 49152 65536]
      ]
      for each format in formats [
        for each tokens in windows [
          settings += [checkpoint = checkpoint quantization = format context-tokens = tokens]
        ]
      ]
    ]
  ]
  output settings
]

to assess-loading :inventory
  about "Classify unavailable tags and excluded windows separately from failed loads. A short prompt cannot establish peak article memory."
[
  output [checks = :inventory checkpoints = 21 requested-formats = 5
          available = 60 unlisted = 45
          excluded = [window-limit = 54 memory-estimate = 3]
          passed = [tokens-16k = 60 tokens-32k = 59 tokens-48k = 32 tokens-64k = 32]
          check = [generated-tokens = 1 match-digest = true match-window = true
                   match-format = true all-model-layers-on-gpu = true]
          article-memory-verified = false]
]

to map-pilot-settings :inventory
  about "Use 60 variants at 16K and 11 at each longer window. Seven settings also belong to the 18-model family comparison."
[
  do assess-loading :inventory as screening
  do select-families as families
  do group-checkpoints as groups
  do cross-settings groups as settings
  shared = families.[1 2 3 4 9 10 11]
  output [families = families precision-panel = settings
          shared-at-16k = shared.count distinct-settings = settings.count + families.count - shared.count
          screening = screening]
]
