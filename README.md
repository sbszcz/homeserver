# Homeserver

My personal home server with ansible.

# Prerequisites

- install [mise](https://mise.jdx.dev)
- install the toolchain (Python, uv, Ansible, ansible-lint) as pinned in
  `mise.toml` / `mise.lock`

  ```bash
  ~ mise install
  ```

- obtain secrets.yaml and vault-key.sh from keepass

Ansible Galaxy dependencies (`requirements.yml`) are installed automatically
before each playbook run via the `deps` task. To install them manually:

```bash
~ mise run deps
```

# Execute main playbook

```bash
~ mise run rp
```

# Other tasks

```bash
~ mise run lint    # ansible-lint
~ mise run ping    # check host connectivity
~ mise run facts   # show ansible facts
~ mise tasks       # list all tasks
```

# Updating tools

Change the version in `mise.toml`, then refresh the lockfile and reinstall:

```bash
~ mise lock
~ mise install
```

Commit `mise.lock` together with `.mise/locks/`.
