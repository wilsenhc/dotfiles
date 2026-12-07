# herdr-automatic-rename config.
# install.sh copies this to ~/.config/herdr-automatic-rename/config.sh; the
# plugin sources it before its defaults, so anything set here wins.
# Full option list: config.example.sh in the plugin's checkout.

# One numbering only: the plugin's "[N] " jump-key prefix on tabs. Workspaces
# and agents stay plain. Setting a kind explicitly (even 0) also strips prefixes
# the plugin already wrote; AUTO_INDEX=0 alone would not clean workspaces/agents.
AUTO_INDEX=0
AUTO_INDEX_WORKSPACES=0
AUTO_INDEX_TABS=1
AUTO_INDEX_AGENTS=0

# Tab name = the agent, not the task/session topic the agent reports.
# 0 also turns off transcript reading (AGENT_TRANSCRIPT only feeds titles).
AGENT_TITLES=0
AGENT_TRANSCRIPT=0

# Do not report per-agent topics to herdr's sidebar ($topic).
PANE_TOPICS=0

# Tab name is the program alone: no "dir › branch ›" in front. 1 restores it.
TAB_CONTEXT=0
