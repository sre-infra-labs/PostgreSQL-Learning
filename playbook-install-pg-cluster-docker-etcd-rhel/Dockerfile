FROM quay.io/centos/centos:stream9

ENV container=docker

# Install systemd, SSH, and base utilities (CentOS Stream 9 uses dnf)
RUN dnf -y install --setopt=install_weak_deps=False \
        systemd \
        dbus-daemon \
        openssh-server \
        sudo \
        python3 \
        python3-pip \
        wget \
        gnupg2 \
        ca-certificates \
        less \
        jq \
        acl \
        iputils \
        iproute \
        procps-ng \
        hostname \
    && dnf clean all \
    && rm -rf /var/cache/dnf

# Remove unnecessary systemd units that break container startup
RUN find /etc/systemd/system /usr/lib/systemd/system \
        -path '*.wants/*' \
        \( -name '*getty*' \
        -o -name '*dnf-makecache*' \
        -o -name '*systemd-timesyncd*' \
        -o -name '*systemd-logind*' \
        -o -name '*systemd-vconsole-setup*' \
        -o -name '*udev*' \) \
        -exec rm -f {} \; 2>/dev/null || true

# Configure SSH daemon (RHEL-family: service is "sshd", config lives in /etc/ssh)
RUN ssh-keygen -A \
    && mkdir -p /run/sshd \
    && sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config \
    && sed -i 's/^#\?PubkeyAuthentication.*/PubkeyAuthentication yes/' /etc/ssh/sshd_config \
    && sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config \
    && sed -i 's/^#\?UsePAM.*/UsePAM yes/' /etc/ssh/sshd_config \
    && echo "AllowUsers ansible" >> /etc/ssh/sshd_config

# Create ansible user with passwordless sudo
# (wheel group is the RHEL convention; sudoers.d entry grants it directly)
RUN useradd -m -s /bin/bash ansible \
    && echo "ansible ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/ansible \
    && chmod 440 /etc/sudoers.d/ansible \
    && mkdir -p /home/ansible/.ssh \
    && chmod 700 /home/ansible/.ssh \
    && chown -R ansible:ansible /home/ansible/.ssh

# Install the controller's public key so `ssh ansible@<container>` works (key auth only).
# 'sshkey' is a named build context = the host's ~/.ssh directory, passed at build time with
#   docker build --build-context sshkey=$HOME/.ssh ...
# Only id_ed25519.pub is copied into the image; private keys are never added to a layer.
COPY --from=sshkey id_ed25519.pub /home/ansible/.ssh/authorized_keys
RUN chown ansible:ansible /home/ansible/.ssh/authorized_keys \
    && chmod 600 /home/ansible/.ssh/authorized_keys

# Enable SSH service
RUN systemctl enable sshd

EXPOSE 22

STOPSIGNAL SIGRTMIN+3
CMD ["/usr/sbin/init"]
