#!/bin/bash -ex
# steps modified from Arch wiki at 
# https://wiki.archlinux.org/title/Install_Arch_Linux_from_existing_Linux#Method_A:_Using_the_bootstrap_tarball_(recommended)
# and https://wiki.archlinux.org/title/installation_guide

#re-exec as sudo
[ "$UID" == "0" ] || exec sudo $0 $@

fingerprint="a8271b34-1576-4fc9-a6b9-a233f8313a30"
path=/run/live/medium
SELF=false
PART=$1
[ -f /.fingerprint ] && F=$(cat /.fingerprint)
[ "$F" == "$fingerprint" ] && SELF=true

umountall(){
    mount | grep $PWD | cut -d' ' -f 3 | sudo xargs umount -l || true #unmount everything related to this directory
    losetup | grep $PWD | cut -d' ' -f 1 | sudo xargs -n1 losetup -d || true #clear any loopbacks
}

#create chroot and switch to that
if ! $SELF; then
    if [ ! -d chroot ]; then #download bootstrap tar if needed
        [ -e  archlinux-bootstrap-x86_64.tar.zst ] || wget https://geo.mirror.pkgbuild.com/iso/latest/archlinux-bootstrap-x86_64.tar.zst -O archlinux-bootstrap-x86_64.tar.zst
        mkdir chroot
        echo $fingerprint > chroot/.fingerprint
        cd chroot
        sudo tar -xf ../archlinux-bootstrap-x86_64.tar.zst --numeric-owner --strip-components=1
        rm -f chroot/etc/hostname
        cd ..
    fi
    sudo cp $0 chroot/bin/mklive
    sudo ln -sf mklive chroot/bin/update
    sudo mount --bind chroot chroot
    sudo arch-chroot ./chroot /bin/mklive $@
    umountall
    exit
else #else do main self-install script

#set up hostname if not set already
if [ ! -e /etc/hostname ]; then
read -p "Set hostname for arch: " newhostname
echo $newhostname > /etc/hostname
cat << END > /etc/hosts
127.0.0.1 localhost
127.0.1.1 $newhostname
END
fi

#setup package manager
echo "Server = https://fastly.mirror.pkgbuild.com/\$repo/os/\$arch" > /etc/pacman.d/mirrorlist
sed -i -e 's/.*ParallelDownloads =.*/ParallelDownloads = 5/g' /etc/pacman.conf
pacman-key --init
pacman-key --populate

#install packages
# pacman -Sy
pacman -Syu --noconfirm --needed \
    amd-ucode apt avahi base base-devel git \
    bash-completion curl dolphin dosfstools debootstrap \
    e2fsprogs efitools efibootmgr firefox gnome-disk-utility \
    gparted grub htop intel-ucode iotop iperf3 konsole kexec-tools \
    less linux linux-firmware-amdgpu linux-firmware-atheros \
    linux-firmware-broadcom linux-firmware-intel linux-firmware-mediatek \
    linux-firmware-nvidia linux-firmware-radeon linux-firmware-realtek \
    lshw mkinitcpio kate ark \
    mokutil nano net-tools networkmanager ntfs-3g openssh \
    plasma-login-manager plasma-meta rsync screen \
    squashfs-tools sudo testdisk wget \
    usbutils chntpw lsof clamav lvm2 unzip mpv vulkan-nouveau \
    vulkan-intel vulkan-radeon zram-generator

#write configs for live boot
cat << END > /etc/crypttab
lower /run/live/medium/Arch/filesystem.esquashfs none plain,x-initrd.attach
END
cat << END > /etc/tmpfiles.d/live.conf
d /run/live/upper 0755 root root - -
d /run/live/work  0755 root root - -
END
cat << END > /etc/fstab.initramfs
/dev/mapper/lower /run/live/lower squashfs loop,ro 0 0
overlay /sysroot overlay lowerdir=/run/live/lower,upperdir=/run/live/upper,workdir=/run/live/work,x-systemd.requires=/run/live/lower 0 0
END
cat <<END > /etc/fstab
tmpfs /run tmpfs defaults,size=90% 0 0
END
cat << END > /etc/mkinitcpio.live.conf
MODULES=(ahci ata_piix vfat squashfs loop overlay ahci sd_mod usb_storage uas mmc_block nvme virtio_scsi virtio_blk)
FILES=(/etc/tmpfiles.d/live.conf)
HOOKS=(systemd microcode keyboard sd-vconsole sd-encrypt strip)
COMPRESSION="zstd"
COMPRESSION_OPTIONS=("-19" "-T0")
MODULES_DECOMPRESS="yes"
END
cat << END > /etc/mkinitcpio.d/linux-live.preset
ALL_config="/etc/mkinitcpio.live.conf"
ALL_kver="/boot/vmlinuz-linux"
PRESETS=('default')
default_image="/boot/initramfs-linux-live.img"
END

# generate locales
echo "en_US.UTF-8 UTF-8" > /etc/locale.gen
locale-gen
touch /etc/vconsole.conf

# configure zram
cat << EOF > /etc/systemd/zram-generator.conf
[zram0]
zram-size = ram * 9 / 10
EOF

# Build ntfs-3g-system-compression
install -d -o nobody -g nobody -m 777 /aur
cd /aur
if [ ! -d ntfs-3g-system-compression-git ]; then
  sudo -u nobody git clone https://aur.archlinux.org/ntfs-3g-system-compression-git.git
  cd ntfs-3g-system-compression-git
  sudo -u nobody makepkg
  pacman -U --noconfirm ntfs-3g-system-compression-git*.pkg.tar.zst
  cd ..
fi

#allow user to switch to ramdisk if needed
cat << 'END' > /bin/live-toram
#!/bin/bash -e
[ "$UID" == "0" ] || exec sudo $0 $@
echo Copying filesystem to memory.
rsync --copy-links --copy-devices --progress /dev/mapper/lower /run/live/filesystem
python3 << EOF
import fcntl
with open('/dev/loop1') as loop, open('/run/live/filesystem') as dest:
    fcntl.ioctl(loop,0x4C06,dest.fileno())
EOF
cryptsetup close lower
sync
echo flash drive is now safe to unplug
END
chmod +x /bin/live-toram

# set default services
systemctl enable NetworkManager plasmalogin sshd avahi-daemon
systemctl set-default graphical
systemctl mask ldconfig systemd-timesyncd
ldconfig -X

#prompt for username
read -p "Type username: " user
useradd -m $user -s /bin/bash -G wheel && passwd $user && chfn $user && sudo -u $user bash -ex << END
d=\$(mktemp -d)
export XDG_RUNTIME_DIR=\$d
export WAYLAND_DISPLAY=wayland-1
export \$(dbus-launch)
kwin_wayland -s \$WAYLAND_DISPLAY --virtual &
sleep 3
kwriteconfig6 --file kdeglobals --group KDE --key LookAndFeelPackage org.kde.breezedark.desktop
kwriteconfig6 --file kcminputrc --group Keyboard --key NumLock 0 
kwriteconfig6 --file ksplashrc --group Ksplash --key Theme org.kde.breeze.desktop 
kwriteconfig6 --file ksmserverrc --group General --key confirmLogout False
kwriteconfig6 --file PlasmaDiscoverUpdates --group Global --key UseUnattendedUpdates false 
kwriteconfig6 --file powerdevilrc --group Battery --group SuspendAndShutdown --key AutoSuspendAction 0 
kwriteconfig6 --file powerdevilrc --group AC --group SuspendAndShutdown --key AutoSuspendAction 0 
kwriteconfig6 --file plasma-welcomerc --group General --key LastSeenVersion "100"
kwriteconfig6 --file plasma-welcomerc --group General --key ShowUpdatePage false
timeout 3 firefox || [ \$? -eq 124 ]
cat << EOF > /home/$user/.config/mozilla/firefox/*.default-release/prefs.js
user_pref("browser.engagement.fxa-toolbar-menu-button.has-used", true);
user_pref("browser.newtabpage.activity-stream.feeds.section.topstories", false);
user_pref("browser.newtabpage.activity-stream.feeds.topsites", false);
user_pref("browser.newtabpage.activity-stream.widgets.enabled", false);
user_pref("identity.fxaccounts.toolbar.appMenuSignInPromo.dismissed", true);
user_pref("identity.fxaccounts.toolbar.syncSetup.panelAccessed", true);
user_pref("browser.newtabpage.activity-stream.newtabAdSize.billboard", false);
user_pref("browser.newtabpage.activity-stream.discoverystream.promoCard.enabled", false);
user_pref("browser.uiCustomization.state", "{\\"placements\\":{\\"widget-overflow-fixed-list\\":[],\\"unified-extensions-area\\":[],\\"nav-bar\\":[\\"back-button\\",\\"forward-button\\",\\"stop-reload-button\\",\\"customizableui-special-spring1\\",\\"vertical-spacer\\",\\"urlbar-container\\",\\"customizableui-special-spring2\\",\\"downloads-button\\",\\"fxa-toolbar-menu-button\\",\\"reset-pbm-toolbar-button\\",\\"unified-extensions-button\\"],\\"toolbar-menubar\\":[\\"menubar-items\\"],\\"TabsToolbar\\":[\\"tabbrowser-tabs\\",\\"new-tab-button\\",\\"customizableui-special-spring3\\",\\"smartwindow-group-tabs-button\\",\\"ai-window-toggle\\"],\\"vertical-tabs\\":[],\\"PersonalToolbar\\":[\\"import-button\\",\\"personal-bookmarks\\"]},\\"seen\\":[\\"reset-pbm-toolbar-button\\",\\"smartwindow-group-tabs-button\\",\\"ai-window-toggle\\",\\"developer-button\\",\\"screenshot-button\\",\\"ipprotection-button\\"],\\"dirtyAreaCache\\":[\\"nav-bar\\",\\"TabsToolbar\\",\\"vertical-tabs\\",\\"PersonalToolbar\\",\\"toolbar-menubar\\"],\\"currentVersion\\":28,\\"newElementCount\\":3}");
EOF
timeout 3 firefox || [ \$? -eq 124 ]
timeout 3 plasmashell --no-respawn || [ \$? -eq 124 ]
ICONTASKS=\$(cat /home/$user/.config/plasma-org.kde.plasma.desktop-appletsrc | grep -B100 -m1 icontasks|grep '\['|tail -n1)
cat << EOF >> /home/$user/.config/plasma-org.kde.plasma.desktop-appletsrc
\${ICONTASKS}[Configuration][General]
launchers=preferred://browser,preferred://filemanager,applications:systemsettings.desktop,applications:org.kde.konsole.desktop
EOF
sed -i 's|^[[:space:]]*PS1=.*|PS1="\\\\[\\\\033[01;32m\\\\]\\\\u@\\\\h\\\\[\\\\033[00m\\\\]:\\\\[\\\\033[01;34m\\\\]\\\\w\\\\[\\\\033[00m\\\\]\\\\$ "|' /home/$user/.bashrc
END

#add user group to sudo and disable warning
cat << END > /etc/sudoers.d/privacy 
Defaults        lecture = never #Dont nag me
%wheel ALL=(ALL:ALL) ALL
END

#update clamav database
install -d /var/log/clamav -o clamav -g clamav
freshclam

#remake initcpio
rm -f /boot/*.img
mkinitcpio -p linux-live

#set local time zone
ln -sf /usr/share/zoneinfo/America/New_York /etc/localtime

#create encrypted squashfs
systemd-cryptsetup detach newroot ||true #close the encrypted device if its open for some reason
rm -f /run/filesystem.esquashfs.new
truncate -s 4G /run/filesystem.esquashfs.new #allocate backing file. TODO: this will cause problems if the uncompressed root size is >4GB. this will cause problems on FAT filesystems, which this likely will be, since its an efi partition
systemd-cryptsetup attach newroot /run/filesystem.esquashfs.new none plain #map dm-crypt device to backing file
mksquashfs / /dev/mapper/newroot -comp zstd -Xcompression-level 19 -b 256K -noappend -regex -wildcards -e 'home/*/.cache' 'deb' 'deploy' 'proc/*' 'sys/*' 'dev/*' 'run/*' 'tmp/*' 'var/cache/pacman/pkg' 'var/log' 'usr/share/locale/!(en|en_*|locale.alias)' 'filesystem.esquashfs' #create new squashfs on mapped device
size=$(unsquashfs -s /dev/mapper/newroot | grep -i "filesystem size" | cut -d' ' -f3) #get final compressed size
size=$(( $size + 1024 ))
systemd-cryptsetup detach newroot #close
truncate -s $size /run/filesystem.esquashfs.new #truncate backing file
# truncate -s 2G /run/filesystem.esquashfs.new #truncate backing file


#setup debian busybox
if [ ! "$PART" == "" ]; then
[ -d /deb ] || (mkdir -p /deb && debootstrap --variant=minbase --components=main --arch=amd64 trixie /deb)
arch-chroot /deb /bin/bash -lex << END
apt update
apt upgrade -y
apt install -y busybox-static curl efibootmgr linux-image-amd64 mokutil memtest86+ efi-shell-x64 grub-pc grub-efi-amd64-signed
#get busybox for all availablke archs
uname=\$(echo /lib/modules/*/modules.dep|cut -d/ -f4)
base=\$(apt download --print-uris busybox-static|cut -d\  -f1|sed "s/'//g")
for arch in amd64 arm64 armhf i386 loong64 ppc64el riscv64 s390x; do
	[ -f efi/tools/busybox.\$arch ] && continue
	curl "\${base/amd64.deb/\$arch.deb}" | \
	dpkg --fsys-tarfile /dev/stdin | \
	tar xO ./usr/bin/busybox > busybox.\$arch || rm busybox.\$arch
done
#make busyboxrd
rm -rf busyboxrd
mkdir -p busyboxrd
cd busyboxrd
mkdir -p bin dev etc lib lib64 proc sys
MODULES="efivarfs evdev usbhid hid-generic xhci-hcd ehci-hcd uhci-hcd ohci-hcd xhci-pci ehci-pci uhci-pci ohci-pci"
echo \$MODULES|xargs modprobe -aS \$uname --show-depends |cut -d" " -f2 | cat - /dev/fd/3 3<< EOF | xargs -i cp -L --parents {} ./
/lib/x86_64-linux-gnu/libcrypto.so.3
/lib/x86_64-linux-gnu/libefivar.so.1
/lib/x86_64-linux-gnu/libkeyutils.so.1
/lib/x86_64-linux-gnu/libcrypt.so.1
/lib/x86_64-linux-gnu/libc.so.6
/lib/x86_64-linux-gnu/libz.so.1
/lib/x86_64-linux-gnu/libzstd.so.1
/lib64/ld-linux-x86-64.so.2
/bin/mokutil
/bin/busybox
EOF
depmod -ab . \$uname
cat << EOF > ./init
#!/bin/busybox sh
/bin/busybox --install -s /bin
modprobe -a \$MODULES
mount -t devtmpfs devtmpfs /dev
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t efivarfs efivarfs /sys/firmware/efi/efivars
if grep -qw "disablesecureboot" /proc/cmdline; then
    set -x
    echo -e '12345678\\n12345678' | mokutil --disable-validation
	echo system will reboot in 5 seconds
	sleep 5
	echo b > /proc/sysrq-trigger
else
  setsid cttyhack /bin/sh
  echo b > /proc/sysrq-trigger
fi
EOF
chmod +x init
END

#get devname from partition name
lsblk
DEV=/dev/$(lsblk -no pkname $PART)
read -p "Will install to $PART ($DEV)"

#install grub
arch-chroot /deb /bin/bash -lex << END
mkdir -p /efi
mount $PART /efi
grub-install --target x86_64-efi --boot-directory /efi/boot --removable --force --skip-fs-probe --efi-directory /efi --no-nvram --uefi-secure-boot $DEV
grub-install --target i386-pc    --boot-directory /efi/boot $DEV
END


mkdir -p $path
sudo mount $PART $path

#copy tools
mkdir -p $path/debian $path/tools
cd /deb/busyboxrd 
find . -print0 | cpio --null -ov --format=newc | gzip -9 > ../busyboxrd.img
cd /deb
cp ./$(readlink /deb/vmlinuz) $path/debian/vmlinuz #copy debian kernel
cp busyboxrd.img $path/debian #copy busyboxrd
cp boot/memtest86+* usr/share/efi-shell-x64/shellx64.efi busybox.* $path/tools #copy tools

#write grub config
mkdir -p $path/boot/grub
cat << 'EOF' > $path/boot/grub/grub.cfg
set default=1
set timeout=20
set gfxmode=auto
set gfxpayload=keep
set check_signatures=no
insmod all_video
insmod gfxterm
insmod gettext
loadfont unicode
terminal_output gfxterm
probe -u $root --set=rootuuid
menuentry "Platform: $grub_platform" {
	echo
}
menuentry "Continue Startup" {
	exit
}
menuentry "Arch 64-bit"{
        linux /Arch/vmlinuz-linux rd.systemd.mount-extra=UUID=$rootuuid:/run/live/medium:auto:defaults,ro SYSTEMD_SULOGIN_FORCE=1
        initrd /Arch/initramfs-linux-live.img
}

menuentry "Arch 64-bit Console"{
        linux /Arch/vmlinuz-linux systemd.unit=multi-user.target rd.systemd.mount-extra=UUID=$rootuuid:/run/live/medium:auto:defaults,ro SYSTEMD_SULOGIN_FORCE=1
        initrd /Arch/initramfs-linux-live.img
}

menuentry "Debian busybox"{
        linux /debian/vmlinuz
        initrd /debian/busyboxrd.img
}

menuentry "Disable Secure Boot"{
		linux /debian/vmlinuz disablesecureboot
		initrd /debian/busyboxrd.img
}

if [ $grub_platform = efi ]; then
	menuentry "Memtest86+ 64 bit (EFI)"{
		linux /tools/memtest86+x64.efi
	}
	menuentry "MOKManager"{
		chainloader /EFI/boot/mmx64.efi
	}
	menuentry "EFI Shell" {
		chainloader /tools/shellx64.efi
	}
	menuentry "EFI Setup" {
		fwsetup
	}
else
	menuentry "Memtest86+ 64 bit (BIOS)"{
		linux /tools/memtest86+x64.bin
	}
fi
menuentry "Reboot" {
	reboot
}
menuentry "Power Off" {
	halt
}
EOF
fi #end of if $INSTALL

#copy kernel and initramfs to live boot drive
mkdir -p $path/Arch
mount -ro remount,rw $path
cp /boot/initramfs-linux-live.img $path/Arch/initramfs-linux-live.img.new
cp /boot/vmlinuz-linux $path/Arch/vmlinuz-linux.new
mv /run/filesystem.esquashfs.new $path/Arch/filesystem.esquashfs.new
sync

#move/overwrite files and reboot
read -p "Press enter to reboot"
mv $path/Arch/vmlinuz-linux.new $path/Arch/vmlinuz-linux
mv $path/Arch/initramfs-linux-live.img.new $path/Arch/initramfs-linux-live.img
mv $path/Arch/filesystem.esquashfs.new $path/Arch/filesystem.esquashfs
if [ "$PART" == "" ]; then
    echo u > /proc/sysrq-trigger
    sync
    echo b > /proc/sysrq-trigger
fi
fi #final elif if running on self