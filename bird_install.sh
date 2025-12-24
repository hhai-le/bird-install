#!/bin/bash
set -euo pipefail

# Configuration
BIRD_VERSION="2.17.3"
BIRD_URL="https://bird.nic.cz/download/bird-${BIRD_VERSION}.tar.gz"
BIRD_SRC_DIR="/usr/src"
BIRD_BUILD_DIR="${BIRD_SRC_DIR}/bird-${BIRD_VERSION}"

# Formatting
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# Check for root
if [[ $EUID -ne 0 ]]; then
   log_error "This script must be run as root"
   exit 1
fi

# Load external configuration
load_config() {
    local config_file=".env.bird"
    if [[ -f "$config_file" ]]; then
        log_info "Loading configuration from $config_file..."
        # Source the file but export variables so they are available
        set -a
        source "$config_file"
        set +a
    else
        log_info "No external configuration file found ($config_file). Using interactive mode."
    fi
}

# Interactive Prompts
get_user_input() {
    # Try loading config first
    load_config

    # Check if variables are already set from config file
    if [[ -n "${ROUTER_ID:-}" ]] && [[ -n "${ANNOUNCE_PREFIX:-}" ]]; then
        log_info "Configuration loaded from file:"
        echo "  Router ID: $ROUTER_ID"
        echo "  Announce Prefix: $ANNOUNCE_PREFIX"
        if [[ -n "${BGP_NEIGHBORS:-}" ]]; then
             echo "  BGP Neighbors defined: ${#BGP_NEIGHBORS[@]}"
        fi
        return 0
    fi

    echo -e "${GREEN}Please provide the following configuration details:${NC}"
    
    while [[ -z "${ROUTER_ID:-}" ]]; do
        read -p "Enter Router ID (e.g., 1.1.1.1): " ROUTER_ID
    done

    while [[ -z "${ANNOUNCE_PREFIX:-}" ]]; do
        read -p "Enter Announce Prefix (e.g., 192.168.1.0/24 or 1.2.3.4/32): " ANNOUNCE_PREFIX
    done

    while [[ -z "${BGP_PASSWORD:-}" ]]; do
        read -p "Enter BGP Authentcation Password: " BGP_PASSWORD
    done

    log_info "Configuration captured:"
    echo "  Router ID: $ROUTER_ID"
    echo "  Announce Prefix: $ANNOUNCE_PREFIX"
    echo "  BGP Password: <hidden>"
    
    read -p "Is this correct? (y/n): " confirm
    if [[ "$confirm" != "y" ]]; then
        unset ROUTER_ID ANNOUNCE_PREFIX BGP_PASSWORD
        get_user_input
    fi
}

check_command() {
    if ! command -v "$1" &> /dev/null; then
        log_warn "$1 is not installed. Attempting installation..."
        return 1
    fi
    return 0
}

install_dependencies() {
    log_info "Updating package lists..."
    apt-get update -qq

    log_info "Installing build dependencies..."
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        gcc \
        g++ \
        build-essential \
        bison \
        m4 \
        flex \
        libncurses-dev \
        libreadline-dev \
        libssh-dev \
        wget \
        ca-certificates \
        curl > /dev/null
}

setup_users() {
    log_info "Setting up users and groups..."
    if ! getent group bird > /dev/null; then
        groupadd -r bird
    fi
    if ! getent passwd bird > /dev/null; then
        useradd -r -g bird -d /var/lib/bird -s /sbin/nologin -c "BIRD Internet Routing Daemon" bird
    fi
}

setup_directories() {
    log_info "Creating directories..."
    mkdir -p /etc/bird/bird.conf.d
    mkdir -p /run/bird
    mkdir -p /usr/lib/bird
    mkdir -p /var/log
    
    # Ownership
    chown -R bird:bird /run/bird
    chown -R bird:bird /etc/bird
}

install_bird() {
    log_info "Downloading BIRD ${BIRD_VERSION}..."
    cd "${BIRD_SRC_DIR}"
    
    if [[ ! -f "bird-${BIRD_VERSION}.tar.gz" ]]; then
        wget -q "${BIRD_URL}"
    else
        log_info "Archive already exists, skipping download."
    fi

    log_info "Extracting..."
    rm -rf "${BIRD_BUILD_DIR}"
    tar xzf "bird-${BIRD_VERSION}.tar.gz"
    
    log_info "Compiling BIRD..."
    cd "${BIRD_BUILD_DIR}"
    ./configure \
        --prefix=/usr \
        --sysconfdir=/etc/bird \
        --runstatedir=/run/bird \
        --localstatedir=/var \
        --enable-ipv6 \
        --quiet
        
    make -s -j$(nproc)
    make install
    
    log_info "BIRD installed successfully."
}

setup_env_vars() {
    log_info "Configuring environment variables..."
    cat > /etc/bird/envvars << EOF
BIRD_RUN_USER=bird
BIRD_RUN_GROUP=bird
#BIRD_ARGS=
EOF

    cat > /usr/lib/bird/prepare-environment << 'EOF'
#!/bin/sh
set -eu
BIRD_RUN_DIR=/run/bird
. /etc/bird/envvars

mkdir -p "$BIRD_RUN_DIR"
if [ -n "$BIRD_RUN_USER" ]; then
    if ! getent passwd "$BIRD_RUN_USER" >/dev/null; then
        echo "Configured user '$BIRD_RUN_USER' doesn't exist."
        exit 1
    fi
fi
if [ -n "$BIRD_RUN_GROUP" ]; then
    if ! getent group "$BIRD_RUN_GROUP" >/dev/null; then
        echo "Configured group '$BIRD_RUN_GROUP' doesn't exist."
        exit 1
    fi
fi
chown -R "$BIRD_RUN_USER:$BIRD_RUN_GROUP" "$BIRD_RUN_DIR"
chmod 775 "$BIRD_RUN_DIR"
EOF
    chmod +x /usr/lib/bird/prepare-environment
    chmod +x /etc/bird/envvars
}

setup_config() {
    log_info "Generating BIRD configuration..."
    
    # Determine configuration method, default to ibgp (robust)
    local method="${CONFIG_METHOD:-ibgp}"
    log_info "Configuration method: $method"
    
    # --- COMMON HEADER ---
    cat > /etc/bird/bird.conf << EOF
log "/var/log/bird.log" { debug, trace, info, remote, warning, error, auth, fatal, bug };

router id $ROUTER_ID;

# Device protocol is needed for both
protocol device {
    scan time 10;
}
EOF

    # --- METHOD LOGIC ---
    if [[ "$method" == "anycast" ]]; then
        # === METHOD 1: ANYCAST (Simple) ===
        # Matching bird.conf.example pattern
        log_info "Using Anycast configuration pattern..."
        
        cat >> /etc/bird/bird.conf << EOF

# Restrict to loopback only
protocol direct {
    interface "lo";
}

protocol kernel {
    persist;
    scan time 60;
    import all;
    export all;
}

# Anycast Filter: Announce what is on loopback
filter anycast_bgp {
  accept;
}

# BGP Template (implicit)
EOF

        # Generate Neighbors
        if [[ -n "${BGP_NEIGHBORS:-}" ]]; then
            local i=1
            for neighbor in "${BGP_NEIGHBORS[@]}"; do
                read -r N_IP N_AS N_PASS <<< "$neighbor"
                cat >> /etc/bird/bird.conf << EOF

protocol bgp neighbor_${i} {
    local as ${LOCAL_AS:-65000};
    source address $ROUTER_ID;
    import none;
    export filter anycast_bgp;
    graceful restart on;
    neighbor $N_IP as $N_AS;
    password "$N_PASS";
}
EOF
                ((i++))
            done
        fi
        
    else
        # === METHOD 2: iBGP (Robust / Default) ===
        # Matching bird.conf.example2 pattern
        log_info "Using iBGP configuration pattern..."
        
        cat >> /etc/bird/bird.conf << EOF

protocol direct {
    ipv4;
    interface "*";
}

protocol kernel {
    ipv4 {
        import all;
        export all;
    };
    persist;
}

protocol kernel {
    ipv6 { export all; };
}

# ---- Filters ----
filter ibgp_in_v4 {
    # Basic safety: accept default, reject all
    if net ~ [ 0.0.0.0/0 ] then accept;
    reject;
}

filter ibgp_out_v4 {
    # Using ANNOUNCE_PREFIX as the primary exported route
    if net ~ [ $ANNOUNCE_PREFIX ] then accept;
    reject;
}
EOF

        # Generate Neighbors
        if [[ -n "${BGP_NEIGHBORS:-}" ]]; then
            local i=1
            for neighbor in "${BGP_NEIGHBORS[@]}"; do
                read -r N_IP N_AS N_PASS <<< "$neighbor"
                cat >> /etc/bird/bird.conf << EOF

protocol bgp ibgp_to_neighbor_${i} {
    local as ${LOCAL_AS:-65000};
    neighbor $N_IP as $N_AS;
    source address $ROUTER_ID;
    password "$N_PASS";
    
    ipv4 {
        next hop self;
        import filter ibgp_in_v4;
        export filter ibgp_out_v4;
    };
}
EOF
                ((i++))
            done
        fi
    fi

    log_warn "No BGP neighbors defined. BGP section will be empty." || true

    log_info "Configuration file created at /etc/bird/bird.conf"
}

setup_systemd() {
    log_info "Setting up systemd service..."
    cat > /lib/systemd/system/bird.service << 'EOF'
[Unit]
Description=BIRD Internet Routing Daemon
After=network.target

[Service]
EnvironmentFile=/etc/bird/envvars
ExecStartPre=/usr/lib/bird/prepare-environment
ExecStartPre=/usr/sbin/bird -p
ExecReload=/usr/sbin/birdc configure
ExecStart=/usr/sbin/bird -f -u $BIRD_RUN_USER -g $BIRD_RUN_GROUP $BIRD_ARGS
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

    # Configure logging
    if [[ ! -f /var/log/bird.log ]]; then
        touch /var/log/bird.log
        chown bird:bird /var/log/bird.log
    fi

    systemctl daemon-reload
    systemctl enable bird || true
}

# Main Execution Plan
get_user_input
install_dependencies
setup_users
setup_directories
install_bird
setup_env_vars
setup_config
setup_systemd

log_info "Installation and setup complete!"
log_info "You can start BIRD with: systemctl start bird"
