# Automatic relay deploys

When a push to `main` touches `relay/`, the **Deploy relay** workflow
(`.github/workflows/deploy-relay.yml`) runs the relay tests on GitHub. If they pass, it logs in to the
server with a deploy key and asks for `deploy <commit>`. You can also start it by hand
(Actions → Deploy relay → Run workflow, on `main`).

The deploy key can do one thing only. In `authorized_keys` it is tied to a forced command, so whatever
GitHub asks for, the server runs `~/symbiscord/deploy.sh`. That script accepts only
`deploy <40-character commit id>`. It then:

1. fetches the public repo into `~/symbiscord/src` and refuses commits that aren't on `main`;
2. keeps a copy of the running code in `~/symbiscord/relay-prev`;
3. copies `relay/` over `~/symbiscord/relay`, keeping `.env`, `relay.db`, the token, `.venv` and
   `media-cache`;
4. runs `pip install -e .` if `pyproject.toml` changed;
5. restarts `symbiscord` and waits up to 40 s for `/health`. If the relay doesn't come back, it puts
   the previous code back and restarts again.

Every run adds a line to `~/symbiscord/deploy.log`. The script never prints `.env`. It reads only
`RELAY_PORT` from it, to find `/health`.

`deploy.sh` on the server is **not** updated by deploys: a commit can't change what the key is allowed
to run. After changing `relay/deploy/deploy.sh`, copy it to the server by hand (step 2).

## One-time setup

Run these on your computer, from the repo root. Nothing secret is printed, and the private key is
deleted at the end.

1. Make a key just for deploys:

   ```bash
   ssh-keygen -t ed25519 -N "" -C symbiscord-deploy -f /tmp/symbiscord-deploy
   ```

2. Put the script on the server:

   ```bash
   scp relay/deploy/deploy.sh ubuntu@84.235.185.250:symbiscord/deploy.sh
   ssh ubuntu@84.235.185.250 chmod 755 symbiscord/deploy.sh
   ```

3. Allow the key, for that script only (`restrict` also turns off port forwarding and a terminal):

   ```bash
   ssh ubuntu@84.235.185.250 "echo 'command=\"/home/ubuntu/symbiscord/deploy.sh\",restrict $(cat /tmp/symbiscord-deploy.pub)' >> ~/.ssh/authorized_keys"
   ```

4. Give GitHub the key, the server's address and its host key. They go into an environment
   called `relay`, created by the first command:

   ```bash
   gh api -X PUT repos/SSoggyTacoMan/symbiscord/environments/relay
   gh secret set RELAY_DEPLOY_KEY --env relay < /tmp/symbiscord-deploy
   gh secret set RELAY_DEPLOY_HOST --env relay --body "ubuntu@84.235.185.250"
   ssh-keyscan -t ed25519 84.235.185.250 2>/dev/null | gh secret set RELAY_HOST_KEY --env relay
   ```

   Check that the host key is really your server's, by comparing the fingerprints of these two:

   ```bash
   ssh-keyscan -t ed25519 84.235.185.250 2>/dev/null | ssh-keygen -lf -
   ssh ubuntu@84.235.185.250 ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
   ```

5. Delete the private key from your computer: GitHub has it now.

   ```bash
   rm /tmp/symbiscord-deploy /tmp/symbiscord-deploy.pub
   ```

6. Try it: Actions → Deploy relay → Run workflow on `main`. Then check the log:

   ```bash
   ssh ubuntu@84.235.185.250 tail -3 symbiscord/deploy.log
   ```

To turn automatic deploys off, remove the `symbiscord-deploy` line from `~/.ssh/authorized_keys` on
the server. The workflow then fails at the login, and nothing on the server changes.
