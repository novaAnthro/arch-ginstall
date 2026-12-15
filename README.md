# Arch Guide Installer

An interactive Arch Linux installer based on the supplied installation guide.

## Features

- Base installation from the Arch ISO in UEFI mode.
- Interactive selection of a disk and its pre-created partitions.
- Reflector selects fast HTTPS mirrors before any partition is formatted or `pacstrap` is run. The country can be chosen interactively; the default is `Russia`.
- The root partition is formatted as XFS; the separate `/boot` partition is formatted as FAT32.
- The existing EFI System Partition mounted at `/efi` is preserved and is never formatted.
- Installs GRUB, NetworkManager, PipeWire, NVIDIA packages, and the base system.
- Separate post-installation mode for Cinnamon/LightDM, application groups, WireGuard/AmneziaVPN, ViPER4Linux-RE, gaming tools, and Android development tools.

## Requirements and partition layout

Boot the Arch ISO in UEFI mode and connect to the Internet. Create the partitions manually (for example, with `cfdisk`) before running the installer.

The installer expects three separate partitions on the selected disk:

| Mount point | Required format | Behavior |
|---|---|---|
| `/` | XFS | Formatted by the installer |
| `/boot` | FAT32 | Formatted by the installer |
| `/efi` | Existing FAT32 EFI System Partition | Preserved; not formatted |

Secure Boot must be disabled when using the standard unsigned GRUB installation.

## Usage

Download and run from the Arch ISO as root:

```bash
curl -LO https://raw.githubusercontent.com/novaAnthro/arch-ginstall/main/arch-install.sh
chmod +x arch-install.sh
bash arch-install.sh
```

After the base installation, reboot into the installed system and run post-installation as your regular user:

```bash
bash ~/arch-install.sh --post
```

Show help:

```bash
bash arch-install.sh --help
```

## Important notes

- The installer does not create or resize partitions.
- It erases all data on the selected root (`/`) and `/boot` partitions. Verify the selected devices carefully.
- The existing ESP mounted at `/efi` is preserved.
- Windows detection depends on whether `os-prober` can access the Windows EFI loader. If Windows is missing from GRUB, regenerate the GRUB configuration after booting into Arch.
- The default configuration creates 16 GiB of ZRAM and a 32 GiB swap file. Adjust these values if your system has limited RAM or disk space.
- AUR packages and third-party dotfiles are installed only after separate confirmation.
- The script has not been validated through a complete installation on physical hardware. Test it on a virtual machine or a spare drive first.

## Version

`1.2.1`
