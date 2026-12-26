# Put the Noted connector on a small Linux computer

Claude then reads the binders on your OneDrive that you allow it, from anywhere.

You need:
- a computer that stays on, with 64-bit Linux (Intel or AMD) and [Docker Engine 28 or later](https://docs.docker.com/engine/install/) with its buildx plugin, and git
- a Microsoft account whose OneDrive has your binders
- a name in a domain of yours, such as `noted.example.com`. With Cloudflare Tunnel, the domain is at Cloudflare.

Below, write your own name wherever `noted.example.com` stands. Do the steps in order.

## 1. Tell Microsoft about your connector

1. Open https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/CreateApplicationBlade and sign in. If Microsoft says that you have no directory, make a free account at https://azure.microsoft.com/free first, then open the address again.
2. Name: `Noted connector`.
3. Supported account types: the choice that names **any organizational directory and personal Microsoft accounts**.
4. Leave Redirect URI empty. Press **Register**.
5. Copy the **Application (client) ID** from the page that opens. This is the app id. It isn't secret.
6. Open **Authentication** on the left. Under the advanced settings, set **Allow public client flows** to **Yes** and press **Save**.

Make no client secret: none is needed.

## 2. Make the tunnel

If you have a proxy of your own with a certificate, go to step 3.

1. Open https://one.dash.cloudflare.com and choose **Networks**, then **Tunnels** (also shown as Connectors).
2. Press **Create a tunnel**, choose **Cloudflared**, name it `noted` and save it.
3. Choose **Docker**. Copy the command it shows and don't run it. It has the tunnel's token, which is secret: step 3 asks for it.
4. Press **Next**. Add the public hostname: subdomain `noted`, your domain, type **HTTP**, URL `noted:8787`. Leave HTTP Host Header empty. Save.

Don't put Cloudflare Access in front of this name: Claude couldn't get in.

## 3. Install

On the Linux computer:

```sh
git clone https://github.com/NDouve/Noted.git
cd Noted/packages/noted_connector
sudo deploy/noted install
```

It asks for `https://noted.example.com`, the app id, and `tunnel` or `own` for your own proxy. For the tunnel it then asks for the token: paste the command from step 2. Nothing shows while you paste.

It prints the **owner key** once. Put it in your password manager.

Your own proxy must lead the name to `http://127.0.0.1:8787` and pass the `Host` header on unchanged.

If it says that the port is used, choose another: `sudo deploy/noted install --change --port 8788`.

A request whose content hasn't arrived whole within 30 seconds is answered with 408, and its connection is closed.

Then look at every part:

```sh
sudo deploy/noted check
```

It says what is wrong, if anything, and what to do.

## 4. Sign in and choose

1. Open `https://noted.example.com/setup` and enter the owner key.
2. Choose OneDrive as the storage and sign in to Microsoft with the code it shows. If Microsoft doesn't know the app, the app id is wrong: `sudo deploy/noted install --change --app-id ID`.
3. Choose the folders of your binders, and what each binder gives a new connection. Leave filing for step 6.

## 5. Connect Claude

1. Open https://claude.ai/settings/connectors and add a custom connector.
2. Address: `https://noted.example.com/mcp`
3. Press **Connect**. On the page that opens, enter the owner key, look at what Claude gets, and allow it.

Allow only what you started yourself, just now.

## 6. Let Claude file to an inbox, if you want

This is for a personal OneDrive only.

1. On OneDrive, make an empty folder named `Noted probe`.
2. Run the check. It asks you to sign in, and later to delete and to rename a file in that folder:

   ```sh
   sudo deploy/noted probe "Noted probe"
   ```

3. When it says that it passed:

   ```sh
   sudo deploy/noted filing-on
   ```

4. Open `https://noted.example.com/setup`. Under **Connections**, find Claude's card. At each binder it may file to, choose **read and file to its inbox** and press **Change**. What a binder gives new connections doesn't change the ones you have.

Filing is on for the Microsoft account that passed the check. After signing in with another one, nothing is filed until you do steps 1 to 3 again.

Running the check again first switches filing off. When it says that it passed, switch filing on again.

To stop: `sudo deploy/noted filing-off`.

## Later

| To | Run |
|---|---|
| see whether all is well | `sudo deploy/noted check` |
| make a backup | `sudo deploy/noted backup`, or with `--to FOLDER` for another disk |
| put a backup back | `sudo deploy/noted restore FILE`, then do what it says |
| update | `git pull`, then `sudo deploy/noted update` |
| get a new owner key | `sudo deploy/noted replace-owner` |
| change the address, the app id, the port or the tunnel | `sudo deploy/noted install --change` with `--address`, `--app-id`, `--port` or `--proxy tunnel` |
| take it away | `sudo deploy/noted remove`, which says what stays and how to delete it |

A backup holds your OneDrive sign-in: whoever has it can read, change and delete all your files there. If one to another disk was stopped halfway, a part of it stays there until you connect that disk and run `sudo deploy/noted install`; `check` says so until then. If that disk is gone for good, `install` says how to give up that one part.

If a command was stopped halfway, or anything is off: `sudo deploy/noted install`. Do it too when the computer went off or restarted during a backup or an update: the connector may stay stopped until then.
