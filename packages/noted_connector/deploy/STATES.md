# What `deploy/noted` does in each state

`…` stands for a name, a value or Docker's own words. The tests are functions of `test/deploy/deploy_test.sh`, against a fake `docker`; those that begin with `real_` are steps of `test/deploy/deploy_container.sh`, against the real one. `deploy_test.sh` compares the messages and the names of the tests here with the script.

"The settings" are the file `deployment` in `~/.local/state/noted-connector`. Every step that must outlive a stop is saved there first, under `pending`; `install` carries on from it, and so does every other command that changes something.

## Every command

| State | Outcome | What is left | Message | Test |
|---|---|---|---|---|
| Not Linux (macOS, Windows) | Refused | Nothing was made | `This works on Linux only.` | computer_is_refused |
| ARM or another processor | Refused | Nothing was made | `This needs a 64-bit Intel or AMD processor (x86_64). This computer has …` | computer_is_refused |
| No Docker | Refused | Nothing was made | `Docker is missing. Install Docker Engine 28 or later: https://docs.docker.com/engine/install/` | programs_are_missing |
| No `flock` | Refused | Nothing was made | `The program flock is missing. Install the package util-linux (on Alpine: apk add flock).` | programs_are_missing |
| No rights to Docker | Refused | All as it was | `You may not use Docker. Run this with sudo, now and every time.` | no_rights_to_docker, real_no_rights |
| Docker is down | Refused | All as it was | `Docker doesn't answer. Start it (sudo systemctl start docker), then run this again.` | no_rights_to_docker |
| Docker before 28 | Refused | All as it was | `This Docker is version …. Version 28 or later is needed: before it, others in your network can reach a port that is only for this computer.` | computer_is_refused |
| Docker Desktop | Refused | Nothing was made | `This is Docker Desktop. Use Docker Engine on Linux.` | computer_is_refused |
| No memory limits | Refused | Nothing was made | `Docker can't limit a container's memory here (docker info says so).` | computer_is_refused |
| Another `deploy/noted` runs | Refused | The other goes on | `Another deploy/noted is running. Wait until it has ended.` | one_at_a_time |
| Locks hold nobody back | Refused | All as it was | `The file system of … keeps no locks. Use a disk of this computer.` | locks_that_hold_nobody |
| Others can open the settings | Refused | All as it was | `Others can open …, or it isn't yours. Run this as the same user every time.` | rights_of_the_state |
| Damaged settings | Refused; nothing of them is run | All as it was | `… isn't as deploy/noted wrote it. Nothing was changed.` | settings_are_read_not_run |
| The settings can't be written | Refused | The settings before; `install` goes on from them | `The settings can't be written to …. Is the disk full? Free some space, then run this again.` | settings_cannot_be_written |
| A container, volume or network of the same name without our label | Refused | Theirs, untouched | `Docker has a … named "…" that isn't of this installation. It was left as it is. Rename or remove it, then run this again.` | things_of_others |
| A volume that isn't on a plain local disk | Refused | The volume, untouched | `The volume "…" isn't on a plain disk of this computer. It was left as it is.` | volume_elsewhere |
| The disk is full while Docker makes something | Refused | What was done so far; the same command goes on | `The disk is full. Free some space, then run this again.` | disk_is_full |
| Ctrl+C | Stops; a server stopped for a copy starts again | As stopped at that step, below | `Stopped. Run the same command again, or "deploy/noted install" to put the connector right.` | real_interrupted |
| Not installed (all but `install`) | Refused | Nothing | `Nothing is installed.` | nothing_is_installed |

## install

| State | Outcome | What is left | Message | Test |
|---|---|---|---|---|
| First time | Builds, makes the volume, the owner key, the server, the tunnel | All of it running | `The owner key, shown only now. Keep it in a password manager:` `Installed.` | installs, own_proxy, real_install |
| No address given | Refused | Nothing was made | `The public address is missing. Give it with --address https://HOST.` | asks_for_what_is_missing |
| No app id given | Refused | Nothing was made | `The Microsoft app id is missing. README.md, step 1, says where it is. Give it with --app-id ID.` | asks_for_what_is_missing |
| No token given | Refused | Nothing was made | `The tunnel's token is missing. Copy it at Cloudflare and paste it when asked.` | asks_for_what_is_missing |
| A value that can't be | Refused | Nothing was made | `The public address must be like https://noted.example.com, with nothing after it.` `The Microsoft app id must be like 00000000-0000-0000-0000-000000000000. README.md, step 1, says where it is.` `This isn't a tunnel's token. Copy it at Cloudflare and paste it when asked.` `… isn't a port. Give a number from 1 to 65535.` | refuses_what_cannot_be |
| An app id Microsoft doesn't know | Installed; the sign-in in `/setup` is refused, with setup's own message. `check` says only that an id is set | A connector without OneDrive | `The Microsoft app id is set: …. Only a sign-in shows whether it is right.` | checks, real_wrong_app |
| Again, server running | Nothing changes | The same containers and data | `Already installed. It runs.` | installs_again, real_again |
| Again, server stopped | Starts it | The same data | `Already installed. It runs.` | starts_what_is_stopped |
| Volume, no container | Makes the container on it | The same data | `Already installed. It runs.` | volume_without_container |
| Container, no volume | Refused, never an empty volume | The container | `The volume with the connector's data is gone: …. Put a backup back: deploy/noted restore FILE. Without one, start anew: deploy/noted remove --volume …, then deploy/noted install.` | container_without_volume |
| Again, another value | Refused | The settings and containers before | `It is installed with another …. Nothing was changed. To change it: deploy/noted install --change …` | other_values_are_refused |
| `--change` | Makes the server or the tunnel anew | The same data | `Changed.` | changes_a_value, a_new_token |
| `--change`, not installed | Refused | Nothing | `Nothing is installed. Run: deploy/noted install` | a_new_token |
| Port taken, first time | Refused | The volume and the key; `--change --port` goes on | `Port … is used by another program. Choose another: deploy/noted install --change --port PORT` | port_is_taken, real_port |
| Port taken, `--change --port` | Refused | The server on its old port | `Port … is used by another program. Choose another: deploy/noted install --change --port PORT` | port_is_taken |
| The server doesn't answer within a minute | Refused | The server, its log | `The connector doesn't answer. It says: …` | server_that_says_nothing |
| The image is gone | Refused | The data | `The connector's image is gone from Docker. Run: deploy/noted update` | image_is_gone |
| Stopped before any step | The next `install` goes on. A key that may not have been seen is never kept: the volume is made anew while nothing was in it | What that step had made | `The last … was stopped. Putting the connector right.` | stopped_install, stopped_change |
| Data from before a removal | A backup, then runs on it | The data and the backup | `Backup verified. …` | removes |

## check

It changes nothing, so a stop leaves nothing and a full disk doesn't matter.

| State | Outcome | What is left | Message | Test |
|---|---|---|---|---|
| All well | Ends with 0 | | `The connector runs.` `Filing is off.` | checks, real_install |
| Server stopped | Ends with 1 | | `The connector is stopped. Run: deploy/noted install` | checks_each_part |
| Volume, no container | Ends with 1 | | `The connector isn't there. Run: deploy/noted install` | checks_each_part |
| Container, no volume | Ends with 1 | | `The volume with the connector's data is gone: …. Put a backup back: deploy/noted restore FILE` | container_without_volume |
| Tunnel stopped | Ends with 1 | | `The tunnel is down. Run: deploy/noted install` | checks_each_part, real_tunnel_down |
| A command was stopped | Ends with 1 | | `The last … was stopped. Run: deploy/noted install` | check_after_a_stop |
| Filing on, another Microsoft account | Ends with 1 | | `Filing is on, but the probe hasn't passed for this Microsoft account. Switch it off: deploy/noted filing-off` | account_changes |

What the looks at the port, the tunnel and the public address say is in `tool/look.dart`; its tests are in `test/deploy_tools_test.dart`, and against real containers in real_install, real_tunnel_down, real_wrong_host and real_wrong_certificate.

## probe, filing-on, filing-off

| State | Outcome | What is left | Message | Test |
|---|---|---|---|---|
| `probe`, not signed in | Refused | No pass | `Sign in to Microsoft first: …` | probe_fails |
| `probe` passes | The pass is saved, for this account | The scratch folder without an inbox | `The probe passed. To let AIs you allow it file to inboxes: deploy/noted filing-on` | filing_needs_the_pass, real_filing |
| `probe` fails | The pass before is gone | The probe says what is in the folder | `The probe didn't pass. Filing stays off.` | probe_fails, real_probe_other_account |
| `probe` fails, filing on | The pass before is gone; the server isn't touched | Filing on | `The probe didn't pass, and filing is on. Switch it off: deploy/noted filing-off` | probe_fails |
| `probe` stopped | The pass before is gone | As the probe left the folder | | probe_is_stopped |
| The account changes during `probe` | No pass | | `The probe didn't pass. Filing stays off.` | probe_of_another_account |
| `filing-on` without the pass, or with another account | Refused | Filing off | `Filing can't be switched on: the probe hasn't passed for the Microsoft account the connector uses. Run: deploy/noted probe "Noted probe"` | filing_needs_the_pass, account_changes, real_filing_refused |
| `filing-on`, `filing-off`, first time or again | Makes the server anew when it changes | The same data | `Filing is ….` | filing_needs_the_pass |
| Either, server stopped, or no container | Starts it as it should be | The same data | `Filing is ….` | filing_starts_the_server |
| Either, no volume | Refused | | `The volume with the connector's data is gone: …` | commands_without_a_volume |
| Stopped at any step | `install` goes on | The same data | `The last … was stopped. Putting the connector right.` | stopped_filing |

## backup

| State | Outcome | What is left | Message | Test |
|---|---|---|---|---|
| Server running | Stops it, reads the data twice, compares, starts it | One new file, its owner's only | `Backup verified. …` | backs_up, real_backup |
| Server stopped | The same; it stays stopped | One new file | `Backup verified. …` | backup_of_a_stopped_server |
| Again | Another file; never over one | Both | `The backup can't be written. Is the disk full? Nothing is left of it.` (only when a file has its name) | backup_never_over_a_file |
| `--to`, no such folder | Refused | All as it was | `There is no such folder: …` | backup_goes_elsewhere |
| `--to`, a folder without rights of its own | Refused before the server is stopped | Nothing there | `Others could open a backup in …, and it holds your OneDrive sign-in. Choose a folder that keeps rights.` | backup_that_others_could_open |
| Full disk, or it reads back wrong | Refused | No part of it; the server runs | `The backup can't be written. Is the disk full? Nothing is left of it.` | backup_with_a_full_disk, backup_that_reads_back_wrong |
| No volume | Refused | | `The volume with the connector's data is gone: …. Put a backup back: deploy/noted restore FILE` | commands_without_a_volume |
| Stopped at any step | `install` starts the server and deletes the part | The backups before | `The last … was stopped. Putting the connector right.` | stopped_backup |

## restore

| State | Outcome | What is left | Message | Test |
|---|---|---|---|---|
| Server running or stopped | Into a new volume: ends every connection, clears the defaults, signs out, a new owner key, filing off | The volume before, kept and named | `Restored. Every connection has ended, and the connector is signed out of Microsoft. Now:` | restores, real_restore |
| No such file | Refused | All as it was | `There is no such backup: …` | restore_of_no_backup |
| Not a whole backup, or a full disk | Refused; the server isn't touched | All as it was | `Nothing was restored, and what was there is as it was. …` `The file isn't a whole backup, or the disk is full.` | restore_of_no_backup |
| No volume, or no container | Restores | | `Restored. Every connection has ended, and the connector is signed out of Microsoft. Now:` | restore_without_a_volume |
| Stopped at any step | `install` goes on: with the data before until the restored data is ready, then with that and a new key | The volume before | `The last … was stopped. Putting the connector right.` | stopped_restore |

## update

| State | Outcome | What is left | Message | Test |
|---|---|---|---|---|
| Nothing new | Nothing changes | The same | `Already current. It runs.` | updates |
| A new version | A backup, a copy in a new volume, the new version tried on it, then used | The volume before, kept and named | `Updated.` | updates, real_update |
| The new one doesn't answer | The one before runs again | Its container and data, untouched | `The update failed, and the version before runs with its data. …` | update_goes_back, real_update_fails |
| It can't be built | Refused; the server isn't stopped | All as it was | `… can't be built.` | update_cannot_be_built |
| Full disk while copying | The one before runs again | The backup, if it was made | `The backup before it can't be written. Is the disk full?` `The data can't be copied. Is the disk full?` | update_with_a_full_disk |
| No container, or no image | Updates | The same data | `Updated.` | image_is_gone |
| No volume | Refused | | `The volume with the connector's data is gone: …. Put a backup back: deploy/noted restore FILE` | commands_without_a_volume |
| Stopped at any step | `install` or `update` goes on, with the version before until the new one has answered | The data and the backup | `The last … was stopped. Putting the connector right first.` | stopped_update |

## replace-owner

| State | Outcome | What is left | Message | Test |
|---|---|---|---|---|
| Server running, stopped or gone | A new key; the server is made anew | The connections | `The old owner key has ended. Connections stay.` | replaces_the_owner_key |
| No volume | Refused | | `The volume with the connector's data is gone: …. Put a backup back: deploy/noted restore FILE` | commands_without_a_volume |
| Stopped at any step | `install` makes another new key and shows it | The connections | `The last … was stopped. Putting the connector right.` | stopped_replace_owner |

## remove

| State | Outcome | What is left | Message | Test |
|---|---|---|---|---|
| Installed, server running or stopped | Takes the containers, the network, the token's volume and the images | The data, the backups and the settings, each with its command | `Removed.` | removes, real_remove |
| Again | The list once more | The same | `Already removed.` | removes |
| Stopped at any step | `remove` goes on; `install` puts all back | The data | | stopped_remove |
| `--volume` of the data in use | Refused | All as it was | `The connector uses this volume. To delete all its data, run first: deploy/noted remove` | removes_data_by_name |
| `--volume`, not there or not ours | Refused | All as it was | `There is no such volume: …` `This isn't a volume with the connector's data: …` | removes_data_by_name |
| `--volume` of ours | Deletes it | The rest | `Deleted: …` | removes_data_by_name |

A taken port matters only to a command that makes the server anew; it then fails with the message under `install`, and `install --change --port` goes on. A full disk doesn't hinder `remove`, except that the settings then can't be written (first table).
