export ZSH="$HOME/.oh-my-zsh"

ZSH_THEME="awesomepanda"
plugins=(git)

source $ZSH/oh-my-zsh.sh
alias zshconfig="code ~/.zshrc"

command -v rbenv >/dev/null && eval "$(rbenv init - zsh)"
export PATH="/opt/homebrew/opt/openssl@1.1/bin:$PATH"

export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"  # This loads nvm
[ -s "$NVM_DIR/bash_completion" ] && \. "$NVM_DIR/bash_completion"  # This loads nvm bash_completion
export PATH="$HOME/.local/bin:$PATH"
