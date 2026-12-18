# Creating a New Dev VM on TrueNAS

How to go from nothing to a running dev VM that sets itself up on first boot. Written for TrueNAS 25.10 (Goldeye). Screen and field names come from the [TrueNAS 25.10 VM docs](https://www.truenas.com/docs/scale/25.10/scaletutorials/virtualmachines). If the UI differs, the docs are the reference.

The VM is built from two files:

| File | What it is | Where it comes from |
|---|---|---|
| Ubuntu cloud image (`.img`, a qcow2 file) | A pre-installed Ubuntu 26.04 LTS disk. There is no installer to click through. | Ubuntu's official cloud images |
| Seed image (`seed.iso`) | A tiny disk holding the first-boot config: user, SSH keys, hostname, and "run bootstrap.sh". cloud-init reads it on first boot. | `scripts/make-seed.sh` in this repo |

Neither file contains secrets.

## One-time preparation

### 1. Pick the SSH keys the VM will trust

The seed image lists the public keys allowed to log in. Usually there are two:

- **A key for the current dev VM**, so it can reach the new one. Use a key made for this purpose, not your personal key, so it can be revoked on its own:
  ```
  ssh-keygen -t ed25519 -C "dev-vm-access" -f ~/.ssh/id_devvm
  ```
- **Your laptop's public key**, so you can log in directly.

Only `.pub` files go in. The script refuses anything else.

### 2. Get the Ubuntu cloud image onto TrueNAS

In the TrueNAS web UI, open **System → Shell**, then download the image straight into a dataset. Use a dataset you keep for images; `tank/images` below is a placeholder:

```
cd /mnt/tank/images
curl -fLO https://cloud-images.ubuntu.com/releases/resolute/release/ubuntu-26.04-server-cloudimg-amd64.img
curl -fsSL https://cloud-images.ubuntu.com/releases/resolute/release/SHA256SUMS | grep ' \*ubuntu-26.04-server-cloudimg-amd64.img$' | sed 's/ \*/  /' | sha256sum -c -
```

The last command must print `OK`. If it doesn't, delete the file and download it again.

This is the standard server cloud image. Ubuntu also publishes a "minimal" variant, but it strips things like man pages that a dev box wants.

## Every new VM

### 3. Build the seed image

On any machine with a checkout of this repo and `cloud-localds` (the current dev VM has it):

```
scripts/make-seed.sh --hostname devbox \
  --key ~/.ssh/id_devvm.pub \
  --key ~/path/to/laptop.pub \
  --out seed.iso
```

- To review the config before building it, add `--print`. It prints what the VM will receive and builds nothing.
- `--ref` picks which branch or commit of `bootstrap.sh` runs. The default is `main`.
- Every build gets a new instance ID. A VM booted from it is treated as a brand-new machine, even if it reuses a hostname.

Copy `seed.iso` to your laptop so the TrueNAS UI can upload it, for example `scp devvm:dotfiles/seed.iso .`.

### 4. Create the VM

**Virtual Machines → Add** opens the wizard.

**Operating System**
- Guest Operating System: **Linux**
- Name: the same as `--hostname`
- Boot Method: **UEFI**
- Secure Boot: off. Ubuntu supports it, but it isn't needed and makes troubleshooting harder.
- Start on Boot: on
- Enable Display: optional. The serial shell is enough.

**CPU and Memory**
- Match the current VM: 6 vCPUs and 16 GiB to start. Adjust to what the host can spare.
- CPU Mode: **Host Passthrough** (or Host Model). Ubuntu 26.04's amd64 build requires the x86-64-v3 instruction set (AVX2 and friends). A generic emulated CPU model may hide those instructions, and the VM won't boot.

**Disks**
- Select **Import Image**.
- Image Source: the `.img` from step 2. TrueNAS detects that it is qcow2.
- Zvol Location: the pool or dataset for VM disks.
- Disk Type: **VirtIO**.

**Network Interface**
- Adapter Type: **VirtIO**
- Attach NIC: **the same interface or bridge as the current dev VM.** This puts the new VM on the same isolated segment. The two VMs can reach each other, and neither can reach TrueNAS.

**Installation Media**
- **Upload New Image File** and upload `seed.iso` from your laptop. This attaches it as a CD-ROM. The VM never boots from it; cloud-init only reads it.

**GPU:** leave the defaults, then **Save**. **Don't start the VM yet.**

### 5. Grow the disk before first boot

The imported disk is only a few GB, the size of the cloud image. In **Datasets**, find the new zvol and edit its size to the real target. The current VM has 200 GB.

Do this **before** first boot. On boot, Ubuntu expands its partition to fill the disk automatically.

### 6. Boot

Start the VM. On first boot, cloud-init:
1. sets the hostname
2. creates your user with the SSH keys and no password
3. disables password logins
4. installs a few basics
5. runs `bootstrap.sh` from this repo

Watch progress from **Serial Shell** in the VM's details, or wait a few minutes.

### 7. Find the IP and log in

- Once the guest agent is running, the IP appears in the VM's details in TrueNAS. Otherwise, check your DHCP server's lease list.
- From the current dev VM:
  ```
  ssh -i ~/.ssh/id_devvm <user>@<ip>
  cloud-init status --long          # should say: status: done
  ```
- If bootstrap failed partway, fix the cause in the repo, push, and run it again on the VM. It's idempotent:
  ```
  curl -fsSL https://raw.githubusercontent.com/jacksonblankenship/dotfiles/main/bootstrap.sh | bash
  ```

### 8. Clean up

- Power off, then remove the seed CD-ROM in **Devices**. Leaving it attached is harmless, since cloud-init won't re-run for the same instance ID, but removing it keeps the VM tidy.
- Optionally reserve the VM's IP in your DHCP server so it stays fixed.

## Rebuilding

A rebuild is the same steps without the one-time preparation. Build a new seed (step 3), create a VM (step 4), grow its disk (step 5), and boot. Delete the old VM only after the new one has passed the checks in [design.md](design.md#testing).
