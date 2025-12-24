# BIRD Installation Script

This script automates the installation and configuration of BIRD Internet Routing Daemon on Ubuntu/Debian systems.

It supports two main configuration modes:
1.  **iBGP (Default)**: Robust configuration for peering with core routers using internal BGP.
2.  **Anycast**: Simple configuration for announcing a Loopback IP (VIP) to the network.

## Quick Start

### 1. Interactive Mode
Simply run the script as root. It will ask for the necessary details.

```bash
sudo ./bird_install.sh
```

### 2. Automated Mode (Recommended)
You can pre-configure the installation by creating a `.env.bird` file in the same directory.

1.  Create `.env.bird` (see example below).
2.  Run the script. It will detect the file and skip prompts.

```bash
sudo ./bird_install.sh
```

## Configuration File (.env.bird)

Create a file named `.env.bird` in the same directory with `bird_install.sh`:

```bash
cp .env.bird.example .env.bird
```

```bash
# BIRD Installation Configuration

# --- Identification ---
# Your Router ID (usually your Loopback IP)
ROUTER_ID="1.1.1.1"

# --- Method Selection ---
# "ibgp"    = (Default) Robust peering. Uses Source Address, Filters, and Persist.
# "anycast" = Simple. Binds to Loopback only. Announces everything on Lo.
CONFIG_METHOD="ibgp"

# --- Network Details ---
# The prefix to announce via BGP (subnet or single IP)
# Examples: "192.168.1.0/24" for subnet, "1.2.3.4/32" for single IP
ANNOUNCE_PREFIX="192.168.1.0/24"

# Your Local AS Number
LOCAL_AS="65000"

# --- BGP Neighbors ---
# Space-separated format: "NEIGHBOR_IP NEIGHBOR_AS PASSWORD"
BGP_NEIGHBORS=(
    "10.0.0.2 65001 password123"
    "10.0.0.3 65002 password456"
)
```

## Config Modes Explained

### Mode: `ibgp`
Use this when connecting to upstream routers in your own network.

**Network Diagram:**
```
┌─────────────────────────────────────────────────────────────┐
│                     Your Network (AS 65000)                 │
│                                                             │
│  ┌──────────────────┐         ┌──────────────────┐          │
│  │  Core Router 1   │         │  Core Router 2   │          │
│  │  13.69.23.25     │◄───────►│  13.69.23.26     │          │
│  │  (iBGP Peer)     │         │  (iBGP Peer)     │          │
│  └────────┬─────────┘         └────────┬─────────┘          │
│           │                            │                    │
│           │ iBGP Session               │ iBGP Session       │
│           │ AS 65000                   │ AS 65000           │
│           │                            │                    │
│  ┌────────▼────────────────────────────▼─────────┐          │
│  │         BIRD Server (This Box)                │          │
│  │         Router ID: 13.69.23.21                │          │
│  │         Announces: 29.16.7.11/32              │          │
│  │                                               │          │
│  │  ┌──────────────────────────────────────┐     │          │
│  │  │ Filters:                             │     │          │
│  │  │ • IN:  Accept default route only     │     │          │
│  │  │ • OUT: Export ANNOUNCE_PREFIX only   │     │          │
│  │  └──────────────────────────────────────┘     │          │
│  └───────────────────────────────────────────────┘          │
│                                                             │
└─────────────────────────────────────────────────────────────┘

Traffic Flow:
• Receives default route (0.0.0.0/0) from core routers
• Announces specific prefix (29.16.7.11/32) to core routers
• Core routers distribute this route to rest of network
```

**Features:**
- **Protocol**: Binds to all interfaces (`*`).
- **Source Address**: Forces BGP sessions to use `ROUTER_ID` as source.
- **Filters**:
    - `ibgp_in_v4`: Only accepts default route (0.0.0.0/0).
    - `ibgp_out_v4`: Only exports your `ANNOUNCE_PREFIX`.
- **Kernel**: Enables persistence to keep routes if BIRD restarts.

```mermaid
graph TB
    subgraph YourNetwork ["Your Network (AS 65000)"]
        subgraph BIRDHost ["BIRD Server - 13.69.23.21"]
            Lo["Loopback<br/>13.69.23.21<br/>(Router ID)"]
            BIRD["BIRD Daemon<br/>Local AS: 65000"]
            Kernel[("Kernel Routing Table<br/>Persist: ON")]

            Lo -.-> BIRD
            BIRD <== "Sync Routes" ==> Kernel
        end

        Core1["Core Router 1<br/>13.69.23.25<br/>AS 65000"]
        Core2["Core Router 2<br/>13.69.23.26<br/>AS 65000"]

        Core1 <--> Core2
    end

    BIRD <== "iBGP Session<br/>Src: 13.69.23.21<br/>Password Auth" ==> Core1
    BIRD <== "iBGP Session<br/>Src: 13.69.23.21<br/>Password Auth" ==> Core2

    BIRD -- "Export Filter:<br/>29.16.7.11/32<br/>(ANNOUNCE_PREFIX)" --> Core1
    BIRD -- "Export Filter:<br/>29.16.7.11/32<br/>(ANNOUNCE_PREFIX)" --> Core2

    Core1 -- "Import Filter:<br/>0.0.0.0/0<br/>(Default Route)" --> BIRD
    Core2 -- "Import Filter:<br/>0.0.0.0/0<br/>(Default Route)" --> BIRD

    style BIRD fill:#e1f5ff
    style Kernel fill:#fff4e1
    style Core1 fill:#f0f0f0
    style Core2 fill:#f0f0f0
```

---

### Mode: `anycast`
Use this for simple Anycast nodes (e.g., DNS, CDN endpoints).

**Network Diagram:**
```
┌─────────────────────────────────────────────────────────────┐
│                        Internet / WAN                       │
│                                                             │
│   ┌──────────────┐                    ┌──────────────┐      │
│   │ Edge Router  │                    │ Edge Router  │      │
│   │ 172.16.1.101 │                    │ 172.16.1.102 │      │
│   │  AS 143337   │                    │  AS 143337   │      │
│   └──────┬───────┘                    └──────┬───────┘      │
│          │                                   │              │
│          │ BGP Session                       │ BGP Session  │
│          │ (Same AS - iBGP)                  │ (Same AS)    │
│          │                                   │              │
│   ┌──────▼───────────────────────────────────▼───────┐      │
│   │      BIRD Anycast Node (This Box)                │      │
│   │      Router ID: 13.18.29.17                      │      │
│   │                                                  │      │
│   │   lo: 13.18.29.17 (Anycast VIP)                  │      │
│   │                                                  │      │
│   │   ┌────────────────────────────────────┐         │      │
│   │   │ Filter: anycast_bgp                │         │      │
│   │   │ • Import: NONE (no routes in)      │         │      │
│   │   │ • Export: ALL loopback IPs         │         │      │
│   │   └────────────────────────────────────┘         │      │
│   │                                                  │      │
│   │   Application listening on 13.18.29.17:80        │      │
│   └──────────────────────────────────────────────────┘      │
│                                                             │
└─────────────────────────────────────────────────────────────┘

Traffic Flow:
• BIRD announces loopback IP (13.18.29.17) to both edge routers
• Multiple servers announce the SAME IP (Anycast)
• Routers send traffic to nearest/best server
• Perfect for: DNS, CDN, Load Balancing
```

**Features:**
- **Protocol**: Binds only to Loopback (`lo`).
- **Filters**: Simpler `accept` logic for anything on Loopback.
- **Export**: Exports everything on the Loopback interface.
- **Import**: None - doesn't receive routes from neighbors.

```mermaid
graph TB
    subgraph Internet ["Internet / WAN (AS 143337)"]
        Edge1["Edge Router 1<br/>172.16.1.101<br/>AS 143337"]
        Edge2["Edge Router 2<br/>172.16.1.102<br/>AS 143337"]
    end

    subgraph AnycastNode ["BIRD Anycast Node - 13.18.29.17"]
        Lo["Loopback (lo)<br/>13.18.29.17<br/>(Anycast VIP)"]
        BIRD["BIRD Daemon<br/>Local AS: 143337"]
        App["Application<br/>listening on<br/>13.18.29.17:80"]

        Lo -.-> BIRD
        Lo -.-> App
    end

    BIRD <== "iBGP Session<br/>Password Auth" ==> Edge1
    BIRD <== "iBGP Session<br/>Password Auth" ==> Edge2

    BIRD -- "Export: ALL<br/>loopback IPs<br/>(Filter: accept)" --> Edge1
    BIRD -- "Export: ALL<br/>loopback IPs<br/>(Filter: accept)" --> Edge2

    Edge1 -. "Import: NONE" .-> BIRD
    Edge2 -. "Import: NONE" .-> BIRD

    Edge1 == "Traffic to<br/>13.18.29.17" ==> Lo
    Edge2 == "Traffic to<br/>13.18.29.17" ==> Lo

    Note1["Note: Multiple servers<br/>announce SAME IP<br/>(Anycast)"]

    style BIRD fill:#e1f5ff
    style Lo fill:#ffe1e1
    style App fill:#e1ffe1
    style Edge1 fill:#f0f0f0
    style Edge2 fill:#f0f0f0
    style Note1 fill:#fffacd
```
