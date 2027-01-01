# What `deploy/noted` does in each state

`…` stands for a name, a value or Docker's own words. The tests are functions of `test/deploy/deploy_test.sh`, against a fake `docker`; those that begin with `real_` are steps of `test/deploy/deploy_container.sh`, against the real one. `deploy_test.sh` compares the messages and the names of the tests here with the script.

"The settings" are the file `deployment` in `~/.local/state/noted-connector`. Every step that must outlive a stop is saved there first, under `pending`; `install` carries on from it, and so does every other command that changes something.

A look at Docker has three answers: there, not there, and none. "Not there" is only what Docker says itself; without an answer the command ends, and what runs goes on.

## Every command

| State | Outcome | What is left | Message | Test |
|---|---|---|---|---|
| Not Linux (macOS, Windows) | Refused | Nothing was made | `This works on Linux only.` | computer_is_refused |
| ARM or another processor | Refused | Nothing was made | `This needs a 64-bit Intel or AMD processor (x86_64). This computer has …` | computer_is_refused |
| No Docker | Refused | Nothing was made | `Docker is missing. Install Docker Engine 28 or later: https://docs.docker.com/engine/install/` | programs_are_missing |
| No `flock` | Refused | Nothing was made | `The program flock is missing. Install the package util-linux (on Alpine: apk add flock).` | programs_are_missing |
| No rights to Docker | Refused | All as it was | `You may not use Docker. Run this with sudo, now and every time.` | no_rights_to_docker, real_no_rights |
| Docker is down | Refused | All as it was | `Docker doesn't answer. Start it (sudo systemctl start docker), then run this again.` | no_rights_to_docker |
| Docker gives no answer about a container, a volume, a network or an image | The command ends there | What runs goes on; the data and every volume stay. `install` goes on from it | `Docker doesn't say …. Nothing more was done. Run this again.` | docker_does_not_say, failed_change, failed_backup, failed_update, failed_restore, failed_remove, failed_remove_data |
| Docker before 28 | Refused | All as it was | `This Docker is version …. Version 28 or later is needed: before it, others in your network can reach a port that is only for this computer.` | computer_is_refused |
| Docker Desktop | Refused | Nothing was made | `This is Docker Desktop. Use Docker Engine on Linux.` | computer_is_refused |
| No memory limits | Refused | Nothing was made | `Docker can't limit a container's memory here (docker info says so).` | computer_is_refused |
| No buildx (`install`, `update`, and every other command that changes something, but `remove`, when the tools' image is gone) | Refused | All as it was | `Docker can't build here. Install its plugin buildx (docker-buildx-plugin, docker-buildx or docker-cli-buildx).` | no_buildx |
| Another `deploy/noted` runs | Refused | The other goes on | `Another deploy/noted is running. Wait until it has ended.` | one_at_a_time |
| Locks hold nobody back | Refused | All as it was | `The file system of … keeps no locks. Use a disk of this computer.` | locks_that_hold_nobody |
| The lock can't be written | Refused | All as it was | `This folder can't be written: …` | lock_cannot_be_written |
| Others can open the settings | Refused | All as it was | `Others can open …, or it isn't yours. Run this as the same user every time.` | rights_of_the_state |
| Damaged settings | Refused; nothing of them is run | All as it was | `… isn't as deploy/noted wrote it. Nothing was changed.` | settings_are_read_not_run |
| The settings can't be written | Refused | The settings before; `install` goes on from them | `The settings can't be written to …. Is the disk full? Free some space, then run this again.` | settings_cannot_be_written |
| A container, volume or network of the same name without our label | Refused | Theirs, untouched; one that was stopped stays stopped | `Docker has a … named "…" that isn't of this installation. It was left as it is. Rename or remove it, then run this again.` | things_of_others, starts_only_what_it_stopped |
| A volume that isn't on a plain local disk | Refused | The volume, untouched | `The volume "…" isn't on a plain disk of this computer. It was left as it is.` | volume_elsewhere |
| The disk is full while Docker makes something | Refused | What was done so far; the same command goes on | `The disk is full. Free some space, then run this again.` | disk_is_full |
| Ctrl+C | Stops; a server this command stopped for a copy starts again, by Docker's id of it | As stopped at that step, below | `Stopped. Run the same command again, or "deploy/noted install" to put the connector right.` | real_interrupted, stop_says_so, starts_only_what_it_stopped |
| A reboot or a power cut while the server is stopped for a backup or an update | Docker leaves the server stopped | The data, and the backup if it was made | `check` says it: `The connector is stopped. Run: deploy/noted install` | checks_each_part, stopped_backup, stopped_update |
| A server that was stopped for a copy can't be started again | Ends with 1 | The data; `install` goes on | `The connector is still stopped. Run: deploy/noted install` | server_that_does_not_start_again |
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
| Another token for the tunnel, stopped while it is written | The next `install` asks for the token again and makes the tunnel anew | The token file before or the new one | `The last … was stopped. Putting the connector right.` | token_changed_before_a_stop |
| `--change`, not installed | Refused | Nothing | `Nothing is installed. Run: deploy/noted install` | a_new_token |
| The tunnel's volume, its token kept, is without our label or not on a plain disk | Refused; no tunnel is made on it | The volume, untouched | `Docker has a … named "…" that isn't of this installation.` `The volume "…" isn't on a plain disk of this computer.` | things_of_others, volume_elsewhere |
| Port taken, first time | Refused | The volume and the key; `--change --port` goes on | `Port … is used by another program. Choose another: deploy/noted install --change --port PORT` | port_is_taken, real_port |
| Port taken, `--change --port` | Refused | The server on its old port | `Port … is used by another program. Choose another: deploy/noted install --change --port PORT` | port_is_taken |
| Port taken, `--change --port`, server stopped before | Refused | The data and the settings before; no server runs until `install` | `Port … is used by another program. Choose another: deploy/noted install --change --port PORT` | starts_only_what_it_stopped |
| The server doesn't answer within a minute | Refused | The server, its log | `The connector doesn't answer. It says: …` | server_that_says_nothing |
| The image is gone | Refused | The data | `The connector's image is gone from Docker. Run: deploy/noted update` | image_is_gone |
| Stopped before any step | The next `install` goes on. A key that may not have been seen is never kept: the volume is made anew while nothing was in it | What that step had made | `The last … was stopped. Putting the connector right.` | stopped_install, stopped_change |
| Data from before a removal | A backup, then runs on it | The data and the backup | `Backup verified. …` | removes |

## check

It changes nothing, except that it deletes a part of a backup that a stop left, and gives the plain folder `backups` its rights, as every command does. A stop leaves nothing, and a full disk doesn't matter.

| State | Outcome | What is left | Message | Test |
|---|---|---|---|---|
| All well | Ends with 0 | | `The connector runs.` `Filing is off.` | checks, real_install |
| A sign-in to Microsoft is kept | Says no more than that | | `The connector keeps a sign-in to Microsoft. Only its next use shows whether Microsoft still takes it.` | checks, sign_in_that_ended |
| Microsoft refused the sign-in | Ends with 1 | | `Microsoft doesn't take the connector's sign-in any more. Sign in again: …` | sign_in_that_ended |
| A look fails and says nothing, or ends well with another answer | Ends with 1 | | `The look at … failed and says nothing. Run this again.` | a_look_that_says_nothing |
| Server stopped | Ends with 1 | | `The connector is stopped. Run: deploy/noted install` | checks_each_part |
| Volume, no container | Ends with 1 | | `The connector isn't there. Run: deploy/noted install` | checks_each_part |
| Container, no volume | Ends with 1 | | `The volume with the connector's data is gone: …. Put a backup back: deploy/noted restore FILE` | container_without_volume |
| Tunnel stopped | Ends with 1 | | `The tunnel is down. Run: deploy/noted install` | checks_each_part, real_tunnel_down |
| A command was stopped | Ends with 1 | | `The last … was stopped. Run: deploy/noted install` | check_after_a_stop |
| The server that runs may file, for another Microsoft account | Ends with 1; the server itself files for the account of the pass only | | `Filing is on, but the probe hasn't passed for this Microsoft account, so nothing is filed. Run the probe again, or: deploy/noted filing-off` | account_changes, files_for_one_account |
| Filing off in the settings, the server that runs may still file | Ends with 1 | | `Filing is switched off, but the connector that runs may still file. Run: deploy/noted install` | check_says_what_runs, probe_ends_filing |
| Filing on in the settings, the server that runs doesn't file | Ends with 1 | | `Filing is switched on, but the connector that runs files nothing. Run: deploy/noted filing-on` | check_says_what_runs |
| No server runs | Ends with 1 | | `Nothing is filed while the connector doesn't run.` | check_says_what_runs |

Whether anything is filed is read from the options of the container that runs, not from the settings.

What the looks at the port, the tunnel and the public address say is in `tool/look.dart`; its tests are in `test/deploy_tools_test.dart`, and against real containers in real_install, real_tunnel_down, real_wrong_host and real_wrong_certificate.

## probe, filing-on, filing-off

| State | Outcome | What is left | Message | Test |
|---|---|---|---|---|
| `probe`, not signed in | Refused | No pass; filing off | `Sign in to Microsoft first: …` | probe_fails |
| `probe` passes | The pass is saved, for this account | The scratch folder without an inbox | `The probe passed. To let AIs you allow it file to inboxes: deploy/noted filing-on` | filing_needs_the_pass, real_filing |
| `probe`, filing on | First the pass goes and the server is made anew without filing; `filing-on` after a pass brings it back | Filing off | `Filing is off now. To have it again once the probe has passed: deploy/noted filing-on` | probe_ends_filing, files_for_one_account, real_filing |
| The same, and the server can't be made anew | Nothing is probed | What `check` says of the server that runs | `Filing is switched off, but the connector that runs may still file. Run: deploy/noted install` | probe_ends_filing |
| `probe` fails | The pass before is gone | The probe says what is in the folder | `The probe didn't pass. Filing stays off.` | probe_fails, real_probe_other_account |
| `probe` stopped | The pass before is gone | As the probe left the folder; filing off once the pass is gone | | probe_is_stopped, stopped_probe |
| The sign-in to the probe is to another account or drive than the connector had when it began, also when setup changes to that one and back | No pass; nothing is written there | | `The probe didn't pass. Filing stays off.` | account_changes_and_back, real_probe_other_account |
| The connector's account changes during `probe` | No pass | | `The probe didn't pass. Filing stays off.` | probe_of_another_account |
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
| Again | Another file; never over one | Both | `The backup can't be written. Is the disk full?` `Nothing is left of it.` (only when a file has its name) | backup_never_over_a_file |
| `backups` is a link, or another disk is mounted there | Refused before the server is stopped; `update` too. Every other command goes on, and none changes rights or deletes anything there | All as it was, also a file named `noted.part` | `… is a link or another disk. Backups are written only to a plain folder there. Take the link or the disk away, then run this again. To keep a backup somewhere else, copy the finished file there.` | backups_that_are_a_link, backups_on_another_disk, real_backups_elsewhere |
| A file system without rights | Refused before the server is stopped | Nothing there | `Others could open a backup in …, and it holds your OneDrive sign-in. Use a file system that keeps rights.` | backup_that_others_could_open, update_with_open_backups |
| A disk without hard links | Refused before the server is stopped | Nothing there | `The disk of … keeps no hard links, which a backup needs. Use a home folder on a disk that keeps them.` | backup_without_links |
| Full disk, it reads back wrong, or the disk doesn't take it | Refused | No part of it; the server runs | `The backup can't be written. Is the disk full?` `Nothing is left of it.` | backup_with_a_full_disk, backup_that_reads_back_wrong, backup_the_disk_does_not_take |
| Another folder takes the place of `backups` meanwhile | The part, the comparison and the name are of the folder that was entered; when that one isn't `backups` at the end, refused | The other folder, untouched; nothing of the backup | `The backup can't be written. Is the disk full?` `Nothing is left of it.` | folder_changes_meanwhile, backup_that_is_not_in_its_place |
| Another file gets the name of the part or of the backup meanwhile | Refused; `update` doesn't load it | The other file, untouched; nothing of the backup | `This isn't the file that was written here, so it isn't deleted. Don't restore it, and move it away: …` | file_changes_meanwhile, file_before_the_part |
| The part is moved to another name meanwhile | Refused, and not said that nothing is left | The moved file, with the sign-in in it | `A file of a backup was moved while it was written, and it holds your OneDrive sign-in. Look for it and delete it. It was: …` | part_is_moved |
| A file named `noted.part` or `noted.link` that can't be shown to be from a backup here (also one left by an older script, or with its number lost) | Left, and said by every command; `check` ends with 1; no backup until it is moved away | The file, untouched | `This file can't be shown to be from a backup made here, so it isn't deleted. It may hold your OneDrive sign-in. Move or delete it before the next backup: …` A backup: `No backup is made while this file is there. Move or delete it, then run this again: …` | folder_changes_meanwhile, part_without_a_number |
| A file of a backup can't be deleted | Says each file that is left, by itself, and not that nothing is; every later command tries again and says it, and `check` ends with 1 | The part, with the sign-in in it | `A file of a backup can't be deleted, and it holds your OneDrive sign-in. Delete it: …` | part_that_stays, each_file_that_stays_is_said |
| The server doesn't run again after it | Ends with 1 | The backup, whole; `install` goes on | `Backup verified. …` | server_that_does_not_start_again |
| No volume | Refused | | `The volume with the connector's data is gone: …. Put a backup back: deploy/noted restore FILE` | commands_without_a_volume |
| Stopped at any step | The next command, also `check`, deletes the part first, when `backups` is the plain folder; `install` starts the server | The backups before | `The last … was stopped. Putting the connector right.` | stopped_backup, part_goes_with_the_next_command |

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
| The new one doesn't answer | The one before runs again | Its container and data, untouched | `The update failed, and the version before runs with its data. …` | update_goes_back, a_look_that_says_nothing, real_update_fails |
| The new one answered, but the server can't be made | Ends with 1 | The new version's data; `install` goes on; the volume before is named | `The data as it was before is kept in the volume ….` | names_the_volume_before_it_fails |
| It can't be built | Refused; the server isn't stopped | All as it was | `… can't be built.` | update_cannot_be_built |
| Full disk while copying | The one before runs again | The backup, if it was made | `The backup before it can't be written. Is the disk full?` `The data can't be copied. Is the disk full?` | update_with_a_full_disk |
| The backup is replaced or deleted before the data is copied from it | The one before runs again | The other file, untouched | `The data can't be copied. Is the disk full?` | backup_changes_before_the_update |
| No container, or no image | Updates | The same data | `Updated.` | image_is_gone |
| No volume | Refused | | `The volume with the connector's data is gone: …. Put a backup back: deploy/noted restore FILE` | commands_without_a_volume |
| Stopped at any step | `install` or `update` goes on, with the version before until the new one has answered | The data and the backup | `The last … was stopped. Putting the connector right first.` | stopped_update, part_goes_with_the_next_command |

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
| Stopped at any step | `remove` goes on; `install` puts all back | The data | `The connector uses this volume. To delete all its data, run first: deploy/noted remove` (`--volume`, until `remove` is through) | stopped_remove, data_after_a_stopped_remove |
| An image can't be removed, or Docker doesn't say which volumes stay | The rest is done; ends with 1 | The image | `The image … can't be removed.` `Docker doesn't say which volumes stay. Run this again.` | what_stays_is_said_or_not |
| `--volume` of the data in use | Refused | All as it was | `The connector uses this volume. To delete all its data, run first: deploy/noted remove` | removes_data_by_name |
| `--volume`, not there or not ours | Refused | All as it was | `There is no such volume: …` `This isn't a volume with the connector's data: …` | removes_data_by_name |
| `--volume` of ours | Deletes it | The rest | `Deleted: …` | removes_data_by_name |

A taken port matters only to a command that makes the server anew; it then fails with the message under `install`, and `install --change --port` goes on. A full disk doesn't hinder `remove`, except that the settings then can't be written (first table).
