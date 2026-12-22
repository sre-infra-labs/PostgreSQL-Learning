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
        NetworkManager \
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

# Configure SSH daemon (RHEL-family: service is "sshd")
RUN ssh-keygen -A \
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

# Enable SSH service
RUN systemctl enable sshd

# Set container timezone to India Standard Time (IST)
ENV TZ=Asia/Kolkata
RUN ln -sf /usr/share/zoneinfo/Asia/Kolkata /etc/localtime \
    && echo "Asia/Kolkata" > /etc/timezone

EXPOSE 22

STOPSIGNAL SIGRTMIN+3
CMD ["/usr/sbin/init"]
