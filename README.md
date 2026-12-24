# open-model-installer

Local AI on your own computer, set up with one command.

The installer asks three questions, installs what is missing, downloads a model
that fits your computer, and leaves you with one command, `ai`, that starts it
all. The models run on your own machine.

Built for Apple Silicon Macs. It also runs on Intel Macs and Linux; see
[Where it runs](#where-it-runs) for what has and has not been tested.

![Six models compared on 75 tasks: tasks passed, tokens per second, minutes to finish, and memory in use](docs/model-comparison.png)

The test behind the defaults: 75 graded tasks on a MacBook Pro M5 Max with 64 GB
of memory, with a cloud model alongside for reference. Qwen4 and Qwen3.8 are
what the installer recommends on a Mac like that one.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/nickgamb/open-model-installer/main/install.sh | bash
```

Or clone the project and run it from there:

```bash
git clone https://github.com/nickgamb/open-model-installer.git
cd open-model-installer
./install.sh
```

To see every step without changing anything, add `--dry-run`.

## The three questions

### 1. Which model server?

A model server downloads AI models and runs them on your computer.

| Your computer | Choose | Why |
|---|---|---|
| Apple Silicon Mac (M1 or newer), macOS 15 or newer | **oMLX** | Built for these Macs. In our tests it used less memory than Ollama and started on long prompts sooner. |
| Intel Mac, older macOS, Linux | **Ollama** | Runs on almost anything and has the largest model library. |
| Apple Silicon Mac, and you want to compare | **Both** | They install side by side, and `ai use` switches between their models. |

The installer shows this same guidance, marks the recommended choice for the
computer it is running on, and only offers what that computer can run.

### 2. Which AI client?

| Client | What it is |
|---|---|
| OpenCode | An open-source coding agent in your terminal |
| Codex | OpenAI's terminal coding agent, pointed at your local model |
| Claude Code | Anthropic's terminal coding agent, pointed at your local model |
| Just chat | A plain chat in the terminal, with nothing extra to install |

### 3. Which models?

The list comes from [`models.conf`](models.conf). The installer ticks the best
model that fits your computer's memory, greys out the ones that need more, and
shows the download size of each. You can pick more than one.

## What you get

| Command | What it does |
|---|---|
| `ai` | Start your client with your model, starting the model server first if needed |
| `ai chat` | Plain chat in the terminal |
| `ai status` | What is running, and which model is in use |
| `ai models` | List downloaded models |
| `ai use` | Switch the model `ai` starts with |
| `ai stop` | Stop the model server and free its memory |
| `ai start` | Start the model server without opening a client |

If your computer already has a different command called `ai`, the installer
leaves it alone and names its own `local-ai`.

## Without the questions

Every question has a flag, so the install can run unattended:

```bash
./install.sh --yes
```

```bash
./install.sh --server ollama --client opencode --models qwen3.8-27b,qwen3.5-9b
```

| Flag | Meaning |
|---|---|
| `--server NAME` | `ollama`, `omlx` or `both` |
| `--client NAME` | `opencode`, `codex`, `claude` or `chat` |
| `--models LIST` | Comma-separated ids from the model list, or `recommended` |
| `--models-file F` | Use your own model list |
| `--list-models` | Print the model list for this computer and exit |
| `-y`, `--yes` | Accept the recommended answer to anything not given |
| `--dry-run` | Show every step without changing anything |
| `--no-test` | Skip the final check that the model answers |
| `--plain` | Numbered prompts instead of arrow-key menus |

## The model list

`models.conf` is a plain text file with one model per line:

```
id | server | ref | runs on | download GB | min RAM GB | oMLX settings | name | note
```

For each server, the first model that fits the computer's memory is the one the
installer recommends, so the order of the lines is the order of preference. To
offer a different model, add a line; to change the recommendation, move a line
up. `scripts/check-catalog.sh` confirms that every model in the list still
exists where it is downloaded from, and CI runs it weekly.

The defaults come from a 75-task test (coding, reasoning, tool calls, structured
output, long documents) run on a MacBook Pro M5 Max with 64 GB of memory:

| Model | Server | Tasks passed | Speed | Memory in use |
|---|---|---|---|---|
| Qwen4 35B, 8-bit | oMLX | 72 of 75 | 172 tokens/s | 38 GB |
| Qwen4 35B | oMLX | 70 of 75 | 209 tokens/s | 26 GB |
| Qwen4 35B | Ollama | 71 of 75 | 210 tokens/s | 44 GB |
| Qwen3.8 27B, 8-bit | Ollama | 74 of 75 | 62 tokens/s | 44 GB |
| Qwen3.8 27B, 8-bit | oMLX | 65 of 75 | 51 tokens/s | 40 GB |

The two Qwen3.8 rows are different builds of the same model. On oMLX it wrote
longer replies, and 9 of its 10 misses were replies cut off at the test's
6,000-token limit rather than wrong answers. It was also the quicker of the two
to start on a 31,000-token prompt: 43 seconds against 155.

The smaller models in the list (gpt-oss 20B, Qwen3.5 9B and 4B) were not part of
that test; they are there so computers with less memory have something that fits.

## How it treats your computer

- It installs only what is missing. Anything already there is used as it is.
- On macOS it installs through [Homebrew](https://brew.sh), and installs
  Homebrew first if you do not have it. On Linux it uses each tool's own
  official installer.
- It keeps a list of what it added in `~/.config/open-model-installer/installed`.
- It is safe to run again, for example to add a model or change the client.
- oMLX has a short first-run setup in its own window. The installer opens it
  and waits for you to finish.

## Uninstall

```bash
./uninstall.sh
```

It removes only what the installer added, and asks before deleting models or
uninstalling anything. `--keep-models` leaves the downloads in place, and
`--dry-run` shows what would be removed.

## Where it runs

| Computer | Model server | Status |
|---|---|---|
| Apple Silicon Mac, macOS 15+ | oMLX, Ollama or both | Built and tested here |
| Apple Silicon Mac, older macOS | Ollama | Not yet tested |
| Intel Mac | Ollama | Not yet tested |
| Linux | Ollama | Dry run passes in CI; a full install is not yet tested |
| Windows | Run it inside WSL | Not yet tested |

It needs `curl`, and enough memory and disk for the model you choose; the
installer checks both before it downloads anything. Installing Codex on Linux
also needs Node.js.

If something goes wrong on a setup marked "not yet tested", please open an
issue with the output of `./install.sh --dry-run`.

## License

[![License: MITNC-1.1](https://img.shields.io/badge/License-MITNC--1.1-red.svg)](https://github.com/the-shop/mitnc/blob/v1.1/LICENSE)

[MIT + No Capture (MITNC-1.1)](LICENSE). It grants MIT-style rights to use,
copy, modify, distribute and sell, to everyone except the parties the license
defines as excluded. It is source-available, not OSI open source; "NC" means
No Capture, not NonCommercial. The [LICENSE](LICENSE) file is the full text.
