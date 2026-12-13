# zsh-makefile-autocomplete

A fast, zero-dependency **Zsh plugin** for inline **Makefile autocomplete** and target suggestions. Whenever a `Makefile` (or `GNUmakefile` / `makefile`) is present in your current directory, typing `make` automatically displays available targets right below your prompt so you can filter them as you type and cycle through commands with `Tab` / `Shift-Tab`.

Works out of the box with **Oh My Zsh**, **Zinit**, **Sheldon**, **Antigen**, or plain `~/.zshrc` — and plays nicely alongside `zsh-autosuggestions`, `zsh-syntax-highlighting`, Powerlevel10k, and Starship.

![zsh-makefile-autocomplete demo](assets/demo.gif)

## Features

- **Instant Makefile target discovery:** Automatically detects `GNUmakefile`, `Makefile`, and `makefile` in the current working directory and parses targets while skipping `.PHONY`, variables, and pattern rules.
- **Inline autocomplete below the prompt:** Renders targets cleanly via ZLE `POSTDISPLAY` and `region_highlight` without hijacking your cursor or breaking existing Zsh completion.
- **`Tab` and `Shift-Tab` navigation:** Switch forward and backward through suggested targets with the active selection highlighted (cycling past the last target returns to an empty selection before restarting the loop), then press `Enter` to run. Outside `make` suggestions, `Tab` delegates to your normal Zsh completion.
- **Live prefix filtering:** Keep typing after `make ` (e.g. `make te`) to narrow suggestions in real time; `Tab` cycles only through matching targets.
- **Self-documenting Makefile support:** Automatically displays inline `## description` help comments in aligned columns, or packs plain targets into compact multi-column rows.
- **Fast & lightweight:** Built with pure Zsh modules (`zsh/zselect`, `zsh/stat`, `zle -F`) and caches parsed targets by file path and modification time.

## Example

Given a `Makefile`:

```makefile
.PHONY: build test clean

build: ## Build the project
	go build ./...

test: ## Run unit tests
	go test ./...

clean: ## Remove build artifacts
	rm -rf dist/
```

Type `make` in your terminal:

```text
> make
  build  Build the project
  test   Run unit tests
  clean  Remove build artifacts
```

Press `Tab` to switch between `build`, `test`, and `clean` (or `Shift-Tab` to go back), and press `Enter` to run the selected target.

## Installation

### Manual (`~/.zshrc`)

```zsh
git clone https://github.com/gderiyenko/zsh-makefile-autocomplete.git ~/.zsh/zsh-makefile-autocomplete
echo 'source ~/.zsh/zsh-makefile-autocomplete/zsh-makefile-autocomplete.plugin.zsh' >> ~/.zshrc
```

### Oh My Zsh

```zsh
git clone https://github.com/gderiyenko/zsh-makefile-autocomplete.git \
  ${ZSH_CUSTOM:-~/.oh-my-zsh/custom}/plugins/zsh-makefile-autocomplete
```

Add `zsh-makefile-autocomplete` to your `plugins=(...)` list in `~/.zshrc`:

```zsh
plugins=(... zsh-makefile-autocomplete)
```

### Zinit

```zsh
zinit light gderiyenko/zsh-makefile-autocomplete
```

### Sheldon

```toml
[plugins.zsh-makefile-autocomplete]
github = "gderiyenko/zsh-makefile-autocomplete"
```

### Antigen

```zsh
antigen bundle gderiyenko/zsh-makefile-autocomplete
```

## Configuration

Customize behavior by setting any of these variables in `~/.zshrc`:

| Variable | Default | Description |
| --- | --- | --- |
| `ZSH_MAKEFILE_AUTOCOMPLETE_DELAY` | `0.1` | Configurable idle delay (in seconds) before displaying suggestions after typing `make` |
| `ZSH_MAKEFILE_AUTOCOMPLETE_MAX_ITEMS` | `20` | Maximum number of targets to display |
| `ZSH_MAKEFILE_AUTOCOMPLETE_STYLE` | `fg=8` | ZLE highlight style for suggestion text and descriptions |
| `ZSH_MAKEFILE_AUTOCOMPLETE_TARGET_STYLE` | `fg=6` | ZLE highlight style for target names when descriptions are shown |
| `ZSH_MAKEFILE_AUTOCOMPLETE_SELECTED_STYLE` | `standout` | ZLE highlight style for the currently `Tab`-selected target |

## Tests

Run the automated unit and interactive ZLE (`zpty`) test suite:

```zsh
zsh tests/test_zsh_makefile_autocomplete.zsh
```

## License

MIT License — see [LICENSE](LICENSE) for details.
