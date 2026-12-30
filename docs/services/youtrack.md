# YouTrack

What YouTrack does **now**, for the operator. Updated with each change that changes it.

## Purpose
JetBrains YouTrack, the task tracker of the operator, the household and the coding agents (decision
0008). It replaces Vikunja, which is stopped but keeps its data (PLA-72).

## Behaviour
- Deployment `youtrack` in namespace `productivity`, chart `applications/productivity/youtrack`.
  One pod, with the database inside it; there is no separate database server.
- Address: `https://youtrack.quido.me`, internal gateway only.
- Memory limit 4 GiB; Java takes half of it as heap. Text recognition must stay off: it needs
  2 GB more.
- Licence: free for up to 10 users.

## Data
| PVC | Storage class | Content |
|---|---|---|
| `youtrack-data` | `truenas-iscsi` | Folders `data` (database), `conf` and `logs`. The database must not be on NFS |
| `youtrack-backups` | `truenas-nfs` | Archives of the built-in backup |

Helm and ArgoCD do not delete these PVCs. The archives are not encrypted and are on the same NAS as
the database (PLA-71, PLA-13). There is no alert on a failed backup yet (PLA-70).

## Sign-in
Users sign in with Pocket ID. The settings are in YouTrack, not in git:
Administration > Access Management > Auth Modules > Pocket ID (type OpenID Connect).

| Setting | Value |
|---|---|
| OIDC URL | `https://id.quido.me` (YouTrack finds the other addresses itself) |
| Redirect URI | Shown in the module; registered in the Pocket ID client for YouTrack |
| Scopes | `openid profile email groups` |
| Claims | `sub` (identifier), `preferred_username`, `name`, `email`, `email_verified`, `picture`, `groups` |
| User creation | On: the first sign-in makes the account |

- The first sign-in with Pocket ID made a new account; it did not link to the local account `admin`.
- Keep the local account `admin` and its password sign-in: it is the way in when Pocket ID is down.
- After you remove a user in Pocket ID, also ban the account in YouTrack: YouTrack does not see the
  removal by itself.

### Groups
The Pocket ID client allows only the groups `household` and `operators`: that decides who can sign in.
Each group is linked to a YouTrack group with the same name (tab Group Mapping of the module):

| Group | Rights in YouTrack |
|---|---|
| `operators` | Role System Admin, global |
| `household` | No global role. Add the group to the team of each project that the household shares |

- YouTrack updates the membership only at sign-in. It also removes people who are not in the Pocket ID
  group, so do not add people by hand to a linked group.
- The local account `admin` has its own administrator role, outside these groups.
- **New household member:** add them to `household` in Pocket ID. The first sign-in makes the account and
  sets the group. The free licence stops at 10 users.

## Agents
Coding agents use the MCP server of YouTrack, `https://youtrack.quido.me/mcp`, as the local user
`claude-bot`. The user is not in a linked group. Add it to the team of each project that agents work in.

Once on each workstation:
```bash
claude mcp add -s user --transport http youtrack https://youtrack.quido.me/mcp \
  --header "Authorization: Bearer $(gopass show -o personal/apitoken/youtrack/claude-bot)" >/dev/null
claude mcp get youtrack | grep Status
```
Claude Code keeps the token as plain text in `~/.claude.json`. For a new token: make it in the profile of
`claude-bot` (Account Security, scope YouTrack), update gopass, run `claude mcp remove -s user youtrack`
and add it again. Delete the old token.

## Secrets
None in Vault. Two are only in the YouTrack database, and so also in the backup archives:
- The administrator password, set in the setup wizard. Keep it in the password manager.
- The Pocket ID client secret. If it is lost or leaked, make a new one in Pocket ID and enter it in
  the module.

## First start
1. `just sync youtrack`
2. Get the wizard address with its token:
   `kubectl -n productivity logs deploy/youtrack | grep wizard_token`
3. Open it, keep the base URL `https://youtrack.quido.me`, set the administrator, accept the licence.
4. Administration > Server Settings > Global Settings > Internationalization: check that text
   recognition is off.
5. Administration > Server Settings > Database Backup: location `/opt/youtrack/backups`, schedule
   `0 0 4 * * ?` (each night at 04:00), keep 7. Then select "Back up now".
6. Set up the sign-in with Pocket ID: in Auth Modules, select New module > OpenID Connect, and use the
   values under "Sign-in". Then select Enable and Test login. Make the two groups and link them.

## Upgrade
A new version changes the database. Going back to the old version needs a restore. Renovate makes a
separate pull request for YouTrack and does not merge it.
1. Read the JetBrains upgrade notes for the new version.
2. Select "Back up now", and check that the new archive is there.
3. Merge the pull request, then `just sync youtrack`.

## Recovery steps
They follow the
[JetBrains restore procedure](https://www.jetbrains.com/help/youtrack/server/restore-docker-image-installation.html).
Use the same image version that made the archive.

Tested on 2026-12-30 with version 2026.3.22691: the archive was restored into a temporary pod with
empty storage, YouTrack started, and the operator found the issues in it. **Not tested**: the steps
below as a whole, which move the old data aside on the real volume.

1. Stop YouTrack, and wait until the pod is gone (up to 5 minutes):
   ```bash
   kubectl -n productivity scale deploy/youtrack --replicas=0
   kubectl -n productivity wait --for=delete pod -l app.kubernetes.io/name=youtrack --timeout=360s
   ```
2. Set `ARCHIVE` to the archive name and `VERSION` to the image tag. This pod moves the old folders
   aside (it deletes nothing) and restores the archive:
   ```bash
   kubectl -n productivity apply -f - <<EOF
   apiVersion: v1
   kind: Pod
   metadata:
     name: youtrack-restore
   spec:
     restartPolicy: Never
     securityContext: {runAsUser: 13001, runAsGroup: 13001, fsGroup: 13001}
     initContainers:
       - name: move-old-data
         image: jetbrains/youtrack:$VERSION
         command: [sh, -c, 'set -e; cd /volume; old=old-\$(date +%s); mkdir \$old; mv data conf \$old/; mkdir data conf']
         volumeMounts:
           - {name: data, mountPath: /volume}
     containers:
       - name: restore
         image: jetbrains/youtrack:$VERSION
         args: [restore, /opt/youtrack/backups/$ARCHIVE]
         volumeMounts:
           - {name: data, mountPath: /opt/youtrack/data, subPath: data}
           - {name: data, mountPath: /opt/youtrack/conf, subPath: conf}
           - {name: data, mountPath: /opt/youtrack/logs, subPath: logs}
           - {name: backups, mountPath: /opt/youtrack/backups}
     volumes:
       - name: data
         persistentVolumeClaim: {claimName: youtrack-data}
       - name: backups
         persistentVolumeClaim: {claimName: youtrack-backups}
   EOF
   kubectl -n productivity logs -f youtrack-restore -c restore
   ```
3. When the pod is `Completed`: `kubectl -n productivity delete pod youtrack-restore`, then
   `kubectl -n productivity scale deploy/youtrack --replicas=1`.
4. Sign in and check the newest tasks. Delete the `old-*` folder only after that.
