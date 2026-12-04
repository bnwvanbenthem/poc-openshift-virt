# POC OpenShift Virtualization Landing Zone: VMware exit (brownfield)

| | |
|---|---|
| **Doc type** | Beschrijving van de POC en doelarchitectuur (HLD) |
| **Versie** | 0.1 (concept) |
| **Datum** | 2026-12-04 |
| **Status** | Ter review |
| **Datacenters** | NLASD2, NLRT2 |
| **Gerelateerd** | `lld-workload-template-nlasd2_v5.3`, `lld-workload-template-nlrt2_v5.3` (huidige OCP IPI op VMware), *Red Hat OpenShift Virtualization Architecture Guide v1.0.0* |

---

## Inhoud

1. [Samenvatting](#1-samenvatting)
2. [Aanleiding, doel en scope](#2-aanleiding-doel-en-scope)
3. [Architectuurprincipes](#3-architectuurprincipes)
4. [Overzicht van de landing zone](#4-overzicht-van-de-landing-zone)
5. [Hub: inspoelen van bare metal clusters](#5-hub-inspoelen-van-bare-metal-clusters)
6. [Bouwblok A: Hyperconverged NVMe (ODF)](#6-bouwblok-a-hyperconverged-nvme-odf)
7. [Bouwblok B: SAN (IBM SVC CSI over FC)](#7-bouwblok-b-san-ibm-svc-csi-over-fc)
8. [Netwerkarchitectuur en behoud van IP](#8-netwerkarchitectuur-en-behoud-van-ip)
9. [Architectuur voor migratie (MTV warm migration)](#9-architectuur-voor-migratie-mtv-warm-migration)
10. [Beschikbaarheid: HA binnen DC, DR tussen DC's](#10-beschikbaarheid-ha-binnen-dc-dr-tussen-dcs)
11. [Gedeelde diensten en firewallflows](#11-gedeelde-diensten-en-firewallflows)
12. [Security & operations](#12-security--operations)
13. [Aanpak van de POC, testcases en succescriteria](#13-aanpak-van-de-poc-testcases-en-succescriteria)
14. [Hardware en licenties (indicatie BOM)](#14-hardware-en-licenties-indicatie-bom)
15. [Architectuurbeslissingen (ADR's)](#15-architectuurbeslissingen-adrs)
16. [Risico's en open punten](#16-risicos-en-open-punten)
17. [Bijlage: legenda & referenties](#17-bijlage-legenda--referenties)

---

## 1. Samenvatting

We testen in deze POC of bestaande VM's op VMware **brownfield** naar **OpenShift Virtualization** (OVE, *OpenShift Virtualization Engine*) op bare metal kunnen. Dat moet met **behoud van IP en MAC** en **warm migration** (korte downtime bij de cutover) via het **Migration Toolkit for Virtualization (MTV)**.

`(tijdens de werkelijke migratie gaan er voor grootste gedeelte VMs geen MAC addressen worden behouden)`

De landing zone komt in twee datacenters (**NLASD2** en **NLRT2**) en heeft hoogover twee bouwblokken voor storage:

| Bouwblok | Storage | Gekozen oplossing | Support |
|---|---|---|---|
| **A: HCI** | Lokale NVMe in de compute nodes | **Red Hat OpenShift Data Foundation (ODF, Ceph RBD) internal mode**, subscription tier *Essentials* | Red Hat (zelfde supportlijn als OpenShift) |
| **B: SAN** | IBM SAN Volume Controller via FC HBA's | **IBM Block Storage CSI driver** (gecertificeerde operator) + multipath | IBM (CSI/SVC) + Red Hat (platform) |

De bestaande **hubs** (`nlasd2.mgt.infra.cncp.nl` en `nlrt2.mgt.infra.cncp.nl`, OCP IPI op VMware) spoelen de bare metal clusters in via ACM/MCE, *Central Infrastructure Management* (CIM) en het model *SiteConfig/ClusterInstance* (GitOps). Elke hub beheert alleen de clusters in zijn eigen DC.

**Beschikbaarheid:** binnen een DC is alles **HA** (3 control plane nodes, N+1 workers, live migration, automatische remediation van nodes, redundante storage). Tussen de DC's is het **DR**. Een stretched OpenShift cluster over twee DC's kan alleen met een derde locatie voor het quorum van etcd. Zonder die locatie kiezen we per DC een eigen cluster en richten we DR in via replicatie van storage, backup en GitOps (zie §10).

---

## 2. Aanleiding, doel en scope

### 2.1 Aanleiding
- We moeten weg van VMware (strategisch en kosten).
- Workloads blijven VM's. Herinrichten (nieuwe IP adressen, ander platform) per applicatie is niet haalbaar binnen de planning.
- Onze huidige OpenShift draait als IPI op VMware en is daarom geen doelplatform voor VM's. De **hubs** gebruiken we wel opnieuw voor lifecycle management van de nieuwe bare metal clusters.

### 2.2 Doelen van de POC

| # | Doel | Meetbaar via |
|---|---|---|
| D1 | Bare metal clusters voor OVE reproduceerbaar uitrollen vanaf de bestaande hub per DC (GitOps/ZTP) | TC01..03 |
| D2 | Brownfield migratie van VM's op VMware **met behoud van IP-adres en MAC-adres** | TC10..14 |
| D3 | **Warm migration** met downtime bij de cutover binnen de afgesproken norm (doel: < 15 min per VM, nog te bevestigen) | TC11, TC12 |
| D4 | Bouwblok A: ODF op NVMe valideren (performance, live migration, node failure) | TC20..24 |
| D5 | Bouwblok B: IBM SVC CSI valideren (RWX block, live migration, snapshots/clones, multipath failover) | TC30..35 |
| D6 | HA binnen DC en DR tussen DC's aantonen | TC40..45 |
| D7 | Inpassing in bestaande diensten (ADDS, DNS/NTP, Puppet, Commvault in-guest, Satellite, monitoring) | TC50..55 |
| D8 | Backup en restore van VM's en volumes met OADP, naast Commvault in-guest | TC51, TC55, TC56 |

### 2.3 In scope
- Ontwerp van de landing zone voor NLASD2 en NLRT2 (integratie met de hub, clusters, netwerk, storage).
- Twee bouwblokken: HCI NVMe en SAN (IBM SVC).
- Migratie met MTV vanaf vSphere (warm en cold), Linux en Windows, statische IP en DHCP.
- Tests voor HA binnen een DC en voor DR tussen de DC's.

### 2.4 Out of scope
- Uitrol naar productie en volledige migratiewaves.
- Herhuisvesting van de hubs zelf. Die draaien nu op VMware; hun doelplatform is wel een open punt (zie §16).
- Hosted Control-planes. Noodzakelijk voor de migraties van VMware IPI OCP workload clusters. (aparte POC)
- Containerworkloads en applicatiemodernisering.
- Stretched cluster over twee DC's (alleen als variant beschreven, §10.4).

---

## 3. Architectuurprincipes

| ID | Principe | Toelichting |
|---|---|---|
| P1 | **Elke laag valt onder leverancierssupport** | Geen componenten met alleen community support. Storage via Red Hat (ODF) of IBM (SVC CSI). |
| P2 | **Kosten minimaal** | Subscription voor OVE per socket voor clusters met alleen VM's. ODF in de laagste passende tier. We hergebruiken de bestaande hubs, ADDS en proxy. Backup van VM's en volumes met OADP (inbegrepen in de subscription), Commvault alleen nog in-guest (zie §10.5). |
| P3 | **HA binnen DC, DR tussen DC's** | Geen afhankelijkheid van een derde locatie in het basisontwerp. |
| P4 | **Hub per DC, lokaal autonoom** | Een DC kan zelfstandig worden beheerd en hersteld. Lifecycle is niet afhankelijk van de andere DC. |
| P5 | **Alles declaratief (GitOps)** | Clusters (`ClusterInstance`), operators en config (ACM Policies / Argo CD), netwerken voor VM's en plannen voor MTV staan in Git. |
| P6 | **Netwerk sluit aan op brownfield** | Bestaande VLAN's en gateways van de VM's blijven gelijk. De OVE nodes delen L2 met VMware, zodat IP, MAC, DNS en firewallregels niet wijzigen. |
| P7 | **Scheiding van verkeer** | Management & Backup verkeer van VM's, storage (Ceph/FC) en live migration lopen over gescheiden bonds/VLAN's. |
| P8 | **Bouwblok = failure domain** | HCI en SAN zijn aparte clusters met een eigen lifecycle, zonder gemengde storagetopologie in één cluster. |

---

## 4. Overzicht van de landing zone

### 4.1 Logisch overzicht over beide DC's

```mermaid
%%{init: {'theme':'neutral','themeVariables':{'fontFamily':'Segoe UI, Helvetica, Arial','fontSize':'14px'}}}%%
flowchart LR
    subgraph DC1["DC NLASD2"]
        direction TB
        subgraph HUB1["HUB · nlasd2.mgt.infra.cncp.nl<br/> (bestaand)"]
            ACM1["ACM<br/>CIM · SiteConfig · GitOps"]:::hub
        end
        VMW1["VMware vSphere<br/>(bron)"]:::vmware
        subgraph LZ1["OVE landing zone NLASD2 · bare metal"]
            direction TB
            HCI1["<b>ovehci01</b><br/>Bouwblok A · HCI NVMe<br/>ODF / Ceph RBD"]:::spoke
            SAN1["<b>ovesan01</b><br/>Bouwblok B · SAN<br/>IBM Block CSI (FC)"]:::spoke
        end
        SVC1[("IBM SVC<br/>NLASD2")]:::storage
    end

    subgraph DC2["DC NLRT2"]
        direction TB
        subgraph HUB2["HUB · nlrt2.mgt.infra.cncp.nl<br/> (bestaand)"]
            ACM2["ACM<br/>CIM · SiteConfig · GitOps"]:::hub
        end
        VMW2["VMware vSphere<br/>(bron)"]:::vmware
        subgraph LZ2["OVE landing zone NLRT2 · bare metal"]
            direction TB
            HCI2["<b>ovehci01</b><br/>Bouwblok A · HCI NVMe<br/>ODF / Ceph RBD"]:::spoke
            SAN2["<b>ovesan01</b><br/>Bouwblok B · SAN<br/>IBM Block CSI (FC)"]:::spoke
        end
        SVC2[("IBM SVC<br/>NLRT2")]:::storage
    end

    GIT[("Git · config voor clusters, policies en VM's")]:::ext
    GIT --> ACM1 & ACM2
    ACM1 -- "Provisioning" --> HCI1 & SAN1
    ACM2 -- "Provisioning" --> HCI2 & SAN2
    VMW1 -. "MTV warm" .-> HCI1 & SAN1
    VMW2 -. "MTV warm" .-> HCI2 & SAN2
    SAN1 == "FC A/B" ==> SVC1
    SAN2 == "FC A/B" ==> SVC2
    HCI1 <-. "DR: backup en restore<br/>(optie ODF RDR)" .-> HCI2
    SVC1 <-. "DR: SVC replicatie" .-> SVC2

    classDef hub stroke-width:2px
    classDef spoke stroke-width:2px
    classDef storage stroke-width:2px
    classDef ext stroke-width:1.5px
    classDef vmware stroke-width:1.5px,stroke-dasharray:4 3
    style DC1 stroke-width:2px,stroke-dasharray:6 4
    style DC2 stroke-width:2px,stroke-dasharray:6 4
    style HUB1 stroke-width:1.5px
    style HUB2 stroke-width:1.5px
    style LZ1 stroke-width:1.5px,stroke-dasharray:3 3
    style LZ2 stroke-width:1.5px,stroke-dasharray:3 3
    linkStyle 2,3,4,5 stroke-width:1.5px
    linkStyle 6,7,8,9 stroke-width:2px
    linkStyle 10,11 stroke-width:3px
    linkStyle 12,13 stroke-width:2px
```

### 4.2 Clusteroverzicht

| Cluster (voorstel)¹ | DC | Bouwblok | Rol | Beheerd door hub | Fase |
|---|---|---|---|---|---|
| `ovehci01.nlasd2.wl.infra.cncp.nl` | NLASD2 | A: HCI NVMe | Primair, migratiedoel | `nlasd2.mgt.infra.cncp.nl` | Fase 1 |
| `ovesan01.nlasd2.wl.infra.cncp.nl` | NLASD2 | B: SAN | Primair, migratiedoel | `nlasd2.mgt.infra.cncp.nl` | Fase 1 |
| `ovehci01.nlrt2.wl.infra.cncp.nl` | NLRT2 | A: HCI NVMe | Tegenhanger voor DR / migratiedoel NLRT2 | `nlrt2.mgt.infra.cncp.nl` | Fase 2 |
| `ovesan01.nlrt2.wl.infra.cncp.nl` | NLRT2 | B: SAN | Tegenhanger voor DR / migratiedoel NLRT2 | `nlrt2.mgt.infra.cncp.nl` | Fase 2 |

¹ *Naamgeving nog af te stemmen op de bestaande conventie `ocp<code>01.c<code>.wl.infra.cncp.nl`.*

### 4.3 Waarom aparte clusters per bouwblok?
We hebben ook één cluster per DC met twee node pools (HCI + SAN) overwogen. Dat bespaart drie control plane nodes per DC. We hebben het afgewezen voor de POC (ADR03), omdat:
- We zo min mogelijk 1P/DRP hardware willen verplaatsen voor de POC fase.
- volumes op de SAN alleen aan nodes met FC te koppelen zijn. Daarvoor zijn CSI topologie, node affinity en storage maps in MTV per node pool nodig, wat extra complexiteit geeft.
- een upgrade of storageincident in één bouwblok dan ook het andere raakt.
- de resultaten van de POC per bouwblok zuiver vergelijkbaar moeten zijn.

Voor productie bekijken we deze keuze opnieuw. Gecombineerde clusters blijven daar een optie om kosten te besparen.

---

## 5. Hub: inspoelen van bare metal clusters

### 5.1 Uitgangspunt
- Elke DC heeft een eigen hub (`nlasd2.mgt.infra.cncp.nl` en `nlrt2.mgt.infra.cncp.nl`). Dat zijn OCP IPI clusters op VMware met ACM.
- Een hub op vSphere mag bare metal spokes beheren. De Bare Metal Operator draait dan op de hub zonder eigen provisioning netwerk: we maken een CR `Provisioning` aan met `provisioningNetwork: Disabled` en `watchAllNamespaces: true`.
- De installatie gebruikt de **Assisted Installer / CIM** met **Redfish virtual media**. Er is dus geen provisioning netwerk met PXE/DHCP nodig. Nodes krijgen hun IP statisch via `NMStateConfig` of uit de bestaande DHCP.

### 5.2 Aanvullende componenten op de bestaande hub

| Component | Functie | Nieuw / bestaand |
|---|---|---|
| ACM | Clusterlifecycle, policies, observability | Bestaand |
| Infrastructure Operator (CIM / assisted-service) | Discovery ISO, agent based install | **Nieuw activeren** (`AgentServiceConfig`) |
| Bare Metal Operator (`Provisioning` CR) | `BareMetalHost`, Redfish power/virtual media | **Nieuw** |
| SiteConfig operator | `ClusterInstance` → installatiemanifesten (GitOps ZTP) | **Nieuw** |
| OpenShift GitOps (Argo CD) | Sync van ClusterInstances, policies en configuratie van VM's | Bestaand / uitbreiden |
| TALM | Gecontroleerde uitrol van policies en upgrades per cluster | **Nieuw** |
| Backup van de hub (ACM backup/OADP) | Herstel van de configuratie van de hub | Bestaand / controleren |

### 5.3 Provisioningflow (ZTP)

```mermaid
%%{init: {'theme':'neutral','themeVariables':{'fontFamily':'Segoe UI, Helvetica, Arial','fontSize':'14px'}}}%%
sequenceDiagram
    autonumber
    actor Eng as Platform engineer
    participant Git as Git repo
    participant Argo as Hub · Argo CD
    participant SC as Hub · SiteConfig / CIM
    participant BMO as Hub · Bare Metal Operator
    participant BMC as Server BMC (Redfish)
    participant Node as Bare metal node
    participant Spoke as Spoke cluster

    Eng->>Git: ClusterInstance + BMC secrets (sealed) + NMState
    Git-->>Argo: sync
    Argo->>SC: ClusterInstance → InfraEnv, AgentClusterInstall, BareMetalHost
    SC->>SC: Discovery ISO genereren (image-service route :443)
    BMO->>BMC: Redfish: virtual media mount + power on (:443)
    BMC->>SC: ISO ophalen via image-service (:443)
    Node->>SC: Agent registreert, hardware-inventaris + validaties
    SC->>Node: Installatie RHCOS + OpenShift
    Node-->>Spoke: Cluster up (API :6443)
    SC->>Spoke: klusterlet → ManagedCluster geïmporteerd
    Argo->>Spoke: Day-2 via ACM Policies / Argo: NMState, ODF of IBM CSI, OVE, MTV, NHC
    Note over Spoke: Cluster is "ready for workload" als alle policies Compliant zijn
```

### 5.4 Ordening van de configuratie in Git (voorstel)

```text
gitops/
│   
├── clusters/
│   ├── nlasd2/ovehci01/  (ClusterInstance, NMStateConfig per node, BMC sealed secrets)
│   ├── nlasd2/ovesan01/
│   ├── nlrt2/ovehci01/
│   └── nlrt2/ovesan01/
├── policies/
│   ├── common/        (OAuth/ADDS, proxy, NTP, monitoring, compliance)
│   ├── virtualization/ (HyperConverged CR, MTV, NHC/FAR, descheduler)
│   ├── backup-oadp/   (OADP operator, DataProtectionApplication, BSL, Schedules)
│   ├── storage-odf/   (LSO, StorageCluster, StorageClasses)
│   └── storage-ibm/   (IBM CSI operator, HostDefiner, multipath MachineConfig, SC)
└── workloads/
    ├── networks/      (ClusterUserDefinedNetwork / NAD per VLAN)
    └── mtv/           (Providers, NetworkMaps, StorageMaps, Plans per wave)
```

---

## 6. Bouwblok A: Hyperconverged NVMe (ODF)

### 6.1 Keuze van de storageoplossing

Eisen: geschikt voor OVE (RWX block voor live migration, snapshots/clones), **leverancierssupport** en **zo laag mogelijke kosten**.

| Optie | Live migration (RWX block) | Support | Integratie OVE / MTV / DR | Kostenindicatie | Beoordeling |
|---|---|---|---|---|---|
| **ODF internal mode (Essentials)** | ✔ Ceph RBD RWX block, StorageClass voor virtualisatie | Red Hat (één supportlijn met OCP) | Native: CDI smart clone, snapshots, storage map in MTV, ACM | **Laag tot middel** (per core pair op storage nodes) | **✔ Aanbevolen** |
| ODF internal mode (Advanced) | ✔ | Red Hat | Plus Regional-DR (RBD mirroring via ACM), encryptie per PV met KMS | Middel | Alleen als ODF RDR nodig is (zie §10) |
| IBM Fusion Data Foundation | ✔ (technologie van ODF) | IBM | Gelijk aan ODF | Afhankelijk van het contract met IBM | Alternatief als er een gunstig IBM ELA is |
| Portworx Enterprise | ✔ | Pure Storage | Goed, eigen stack voor DR | Hoog | ✗ Niet kostenefficiënt |
| LINBIT SDS (DRBD) | ✔ | LINBIT | Gecertificeerd, minder native tooling | Laag | Fallback, minder ecosysteem |
| LVM Storage (LVMS) | ✗ geen RWX/geen replicatie | Red Hat | Gericht op single node | Inbegrepen | ✗ Niet geschikt voor HA |

**Advies:** ODF internal mode (Ceph RBD) op de lokale NVMe schijven. Voor de POC volstaat de tier **Essentials**. Upgraden naar **Advanced** is pas nodig als we ODF Regional-DR willen (ADR05). De eenheden en prijs van de licenties moeten we nog bevestigen bij het Red Hat account team, ook in combinatie met OVE.

### 6.2 Clustertopologie bouwblok A

```mermaid
%%{init: {'theme':'neutral','themeVariables':{'fontFamily':'Segoe UI, Helvetica, Arial','fontSize':'13px'}}}%%
flowchart TB
    subgraph CL["ovehci01.&lt;dc&gt;.wl.infra.cncp.nl · Bouwblok A (HCI NVMe)"]
        direction TB
        subgraph CP["Control plane (3× dedicated, klein)"]
            direction LR
            M0["cp-0<br/>etcd · API"]:::cp
            M1["cp-1<br/>etcd · API"]:::cp
            M2["cp-2<br/>etcd · API"]:::cp
        end
        subgraph WK["HCI workers (≥ 3, advies 4 = N+1)"]
            direction LR
            W0["hci-0<br/>KubeVirt · VM's<br/>OSD×n NVMe"]:::worker
            W1["hci-1<br/>KubeVirt · VM's<br/>OSD×n NVMe"]:::worker
            W2["hci-2<br/>KubeVirt · VM's<br/>OSD×n NVMe"]:::worker
            W3["hci-3 (N+1)<br/>KubeVirt · VM's<br/>OSD×n NVMe"]:::worker
        end
        subgraph ODF["ODF StorageCluster (Ceph, replica 3, failure domain = rack)"]
            direction LR
            RBD[("RBD pool<br/>SC: ocs-storagecluster-ceph-rbd-virtualization<br/>RWX Block · default voor VM's")]:::storage
            SNAP[("VolumeSnapshotClass<br/>RBD snapshots / clones")]:::storage
        end
        VIP["API VIP · Ingress VIP<br/>(keepalived)"]:::net
    end
    W0 & W1 & W2 & W3 --- ODF
    CP --- VIP

    classDef cp stroke-width:2px
    classDef worker stroke-width:2px
    classDef storage stroke-width:2px
    classDef net stroke-width:1.5px
    style CL stroke-width:2px,stroke-dasharray:6 4
    style WK stroke-dasharray:3 3
    style ODF stroke-dasharray:3 3
```

### 6.3 Ontwerpkeuzes ODF
- **Local Storage Operator** maakt een `LocalVolumeSet` van alle NVMe devices (behalve de boot disks, bijv. M.2 RAID1). ODF gebruikt die als OSD's.
- **Replica 3** met `failure domain = rack`. Verdeel de HCI nodes over minstens 3 racks (topology label `topology.kubernetes.io/zone` of `rack`). Kan dat niet, dan is `host` het failure domain.
- **Capaciteitsplanning:** bruikbaar ≈ ruw / 3, met max. 75% vulgraad (*nearfull* bij 75 tot 85%). Met N+1 nodes moet de data van één node herbouwd kunnen worden zonder dat de *full ratio* wordt geraakt.
- **Overhead:** reserveer CPU en RAM voor Ceph (MON/MGR/MDS en ca. 2 vCPU + 5 GiB per OSD) bovenop de capaciteit voor VM's. Gebruik de ODF sizing tool voor de definitieve sizing.
- **Netwerk:** het public en cluster network van ODF via **Multus** op een aparte bond (`bond1`, MTU 9000). Zo staat storageverkeer niet op het verkeer van VM's en management (zie §8).
- **StorageClass** `ocs-storagecluster-ceph-rbd-virtualization` (krbd, RWX Block) wordt default voor OVE. CDI StorageProfile: `accessModes: RWX`, `volumeMode: Block`, `cloneStrategy: csi-clone`.
- **Golden images:** boot sources van OVE op RBD voor snelle *smart clones*. Dat is relevant voor nieuwe VM's, niet voor migratie.

---

## 7. Bouwblok B: SAN (IBM SVC CSI over FC)

### 7.1 Componenten

| Component | Functie |
|---|---|
| **IBM Block Storage CSI driver operator** (gecertificeerd door Red Hat, OperatorHub) | Dynamische provisioning van volumes op de SVC, snapshots (FlashCopy), clones, volume expansion |
| **IBM Host Definer** | Maakt per OCP node automatisch hostobjecten (WWPN's) op de SVC aan |
| **Device Mapper Multipath** (MachineConfig) | `multipathd` aan, `/etc/multipath.conf` volgens de best practice van IBM voor SVC (ALUA) |
| **FC zoning** | Single initiator zoning, fabric A en fabric B, per node 2 HBA poorten |
| **Secret + StorageClass(es)** | Management IP en credentials van de SVC (eigen gebruiker voor CSI), pool, `SpaceEfficiency` (thin/compressed/dedup), volume prefix per cluster |

### 7.2 Topologie bouwblok B

```mermaid
%%{init: {'theme':'neutral','themeVariables':{'fontFamily':'Segoe UI, Helvetica, Arial','fontSize':'13px'}}}%%
flowchart LR
    subgraph CL["ovesan01.&lt;dc&gt;.wl.infra.cncp.nl · Bouwblok B (SAN)"]
        direction TB
        subgraph CP["Control plane (3×)"]
            direction LR
            M0["cp-0"]:::cp
            M1["cp-1"]:::cp
            M2["cp-2"]:::cp
        end
        subgraph WK["SAN workers (≥ 3, N+1)"]
            direction TB
            W0["san-0<br/>KubeVirt · VM's<br/>HBA p1 · HBA p2"]:::worker
            W1["san-1<br/>KubeVirt · VM's<br/>HBA p1 · HBA p2"]:::worker
            W2["san-2<br/>KubeVirt · VM's<br/>HBA p1 · HBA p2"]:::worker
        end
        CSI["IBM Block CSI<br/>controller + node DS<br/>Host Definer"]:::csi
    end

    subgraph FAB["SAN fabrics"]
        direction TB
        FA["FC switch<br/>fabric A"]:::fc
        FB["FC switch<br/>fabric B"]:::fc
    end

    subgraph STG["IBM SVC (I/O group, node 1 / node 2)"]
        direction TB
        SVC[("SVC cluster<br/>pool: &lt;ove-pool&gt;<br/>FlashCopy · replicatie")]:::storage
    end

    W0 & W1 & W2 == "port 1" ==> FA
    W0 & W1 & W2 == "port 2" ==> FB
    FA ==> SVC
    FB ==> SVC
    CSI -. "REST/SSH mgmt :443/:22" .-> SVC

    classDef cp stroke-width:2px
    classDef worker stroke-width:2px
    classDef csi stroke-width:1.5px
    classDef fc stroke-width:2px
    classDef storage stroke-width:2px
    style CL stroke-width:2px,stroke-dasharray:6 4
    style WK stroke-dasharray:3 3
    style FAB stroke-dasharray:3 3
    style STG stroke-dasharray:3 3
    linkStyle 0,1,2,6 stroke-width:2.5px
    linkStyle 3,4,5,7 stroke-width:2.5px
    linkStyle 8 stroke-width:1.5px
```

### 7.3 Wat we in de POC moeten aantonen (bouwblok B)
- **RWX raw block volumes** via de IBM CSI (vereist voor live migration), plus de juiste **CDI StorageProfile**.
- Live migration van een VM tussen nodes zonder I/O errors, ook als een multipath pad uitvalt (fabric A uit).
- **Snapshots en clones** (FlashCopy) via `VolumeSnapshotClass`, inclusief snapshots van VM's in OVE.
- Hoe de objectlimieten van de SVC (aantal volumes/hosts/mappings per I/O group) zich verhouden tot het verwachte aantal disks van VM's.
- **Optioneel:** MTV *storage copy offload* (XCOPY). Als de datastores van VMware op dezelfde SVC staan, kopieert de array de data zelf en hoeft de data niet over het netwerk. Ondersteuning voor de SVC/FlashSystem familie en voor warm migration controleren we per versie van MTV.
- **Optioneel:** volumereplicatie naar de SVC in de andere DC via de replicatiefunctie van de CSI (zie §10).

---

## 8. Netwerkarchitectuur en behoud van IP

### 8.1 Uitgangspunten
- **Behoud van IP en MAC:** VM's komen na migratie op **hetzelfde VLAN** met **dezelfde gateway** (bestaande router/firewall). Het VLAN wordt op de ToR switches naar de OVE nodes getrunkt. Tijdens de migratieperiode staan VM's op VMware en op OVE in hetzelfde L2 segment.
- Netwerken voor VM's gebruiken **OVN-Kubernetes localnet** via `ClusterUserDefinedNetwork` (topologie `Localnet`, VLAN tag), gekoppeld aan `br-ex` via een *bridge mapping* in NMState. Er is **geen IPAM**: de VM houdt haar eigen statische IP of DHCP lease.
- Het podnetwerk (OVN) is er alleen voor platformcomponenten. VM's krijgen geen primaire interface op het podnetwerk, tenzij dat expliciet nodig is.
- **Live migration** krijgt een eigen netwerk (NAD op `bond1`). Dat vullen we in via `HyperConverged.spec.liveMigrationConfig.network`.

### 8.2 Netwerkontwerp per node (beide bouwblokken)

```mermaid
%%{init: {'theme':'neutral','themeVariables':{'fontFamily':'Segoe UI, Helvetica, Arial','fontSize':'13px'}}}%%
flowchart LR
    subgraph TOR["Top of Rack (MLAG / vPC paar)"]
        direction TB
        TA["ToR-A"]:::sw
        TB["ToR-B"]:::sw
        OOB["OOB switch"]:::oob
    end

    subgraph NODE["OVE worker node"]
        direction LR
        subgraph NICS["Fysieke poorten"]
            direction TB
            P1["nic1-p1 · 25G"]:::port
            P2["nic2-p1 · 25G"]:::port
            P3["nic1-p2 · 25/100G"]:::port
            P4["nic2-p2 · 25/100G"]:::port
            BMC["BMC · 1G<br/>(iDRAC / iLO)"]:::oob
        end
        B0["<b>bond0</b><br/>802.3ad LACP"]:::bond
        B1["<b>bond1</b><br/>802.3ad LACP · MTU 9000"]:::bond
        BREX["<b>br-ex</b> (OVS)<br/>machine network (native/untagged)<br/>physnet: <i>vmnet</i>"]:::bridge
        subgraph VMNET["Netwerken voor VM's (localnet, trunk)"]
            direction TB
            V1["CUDN vlan-&lt;A&gt;<br/>= VMware portgroup A"]:::vm
            V2["CUDN vlan-&lt;B&gt;<br/>= VMware portgroup B"]:::vm
            V3["CUDN vlan-&lt;…&gt;"]:::vm
        end
        S1["bond1.&lt;vlan-odf-pub&gt;<br/>ODF public (Multus)"]:::stor
        S2["bond1.&lt;vlan-odf-cl&gt;<br/>ODF cluster (Multus)"]:::stor
        LM["bond1.&lt;vlan-lm&gt;<br/>live migration NAD"]:::mgmt
    end

    P1 & P2 --> B0
    P3 & P4 --> B1
    B0 --> BREX
    BREX --> V1 & V2 & V3
    B1 --> S1 & S2 & LM
    TA --- P1 & P3
    TB --- P2 & P4
    OOB --- BMC

    classDef oob stroke-width:1.5px
    classDef bond stroke-width:2px
    classDef bridge stroke-width:2px
    classDef vm stroke-width:2px
    classDef stor stroke-width:2px
    classDef mgmt stroke-width:1.5px
    style TOR stroke-dasharray:3 3
    style NODE stroke-width:2px,stroke-dasharray:6 4
    style NICS stroke-dasharray:2 2
    style VMNET stroke-dasharray:3 3
```

> **Bouwblok B (SAN):** `bond1` draagt alleen live migration (er is geen verkeer van ODF). Storage loopt via 2× FC HBA (fabric A/B), zie §7. Bij nodes met maar 2 datapoorten kan alles op `bond0` met VLAN's. Dat is acceptabel voor de POC, maar niet het advies voor productie.

### 8.3 VLAN's en IP-adressen (in te vullen)

| Netwerk | VLAN | Subnet / range | MTU | Bond | Gateway | Opmerking |
|---|---|---|---|---|---|---|
| OOB / BMC | `<tbd>` | `<tbd>` | 1500 | dedicated | `<tbd>` | Hub moet Redfish :443 bereiken |
| Machine network (node mgmt) | `<tbd>` (native) | `<tbd>` (/26 per cluster) | 1500 | bond0 / br-ex | `<tbd>` | Conform IP's van het managementnetwerk (§11) |
| API VIP / Ingress VIP |  | 2 IP's uit het machine network |  |  |  | DNS: `api.` / `*.apps.` |
| Pool voor MetalLB (optioneel) |  | `<tbd>` |  |  |  | Alleen voor services van het type LoadBalancer (bijv. MTV/monitoring) |
| VLAN's van VM's (bestaand) | **bestaande VLAN ID's van VMware** | **ongewijzigd** | 1500 / bestaand | bond0 trunk | **bestaande gateway** | 1:1 portgroup ↔ CUDN |
| ODF public | `<tbd>` | `<tbd>` (/27, niet gerouteerd) | 9000 | bond1 |  | Alleen bouwblok A |
| ODF cluster | `<tbd>` | `<tbd>` (/27, niet gerouteerd) | 9000 | bond1 |  | Alleen bouwblok A |
| Live migration | `<tbd>` | `<tbd>` (/27, niet gerouteerd) | 9000 | bond1 |  | Beide bouwblokken |

### 8.4 Zo werkt behoud van IP bij brownfield

```mermaid
%%{init: {'theme':'neutral','themeVariables':{'fontFamily':'Segoe UI, Helvetica, Arial','fontSize':'13px'}}}%%
flowchart LR
    GW["Bestaande gateway / firewall<br/>VLAN &lt;A&gt; · 10.x.y.1"]:::fw

    subgraph L2["Eén L2 segment: VLAN &lt;A&gt; (getrunkt naar ESXi én OVE nodes)"]
        direction LR
        subgraph ESX["VMware ESXi cluster"]
            direction TB
            VA["vm-app01<br/>10.x.y.21 · MAC 00:50:56:aa:bb:01<br/><i>nog niet gemigreerd</i>"]:::vmware
            VB["vm-db01 (bron, uit)<br/>10.x.y.22"]:::vmwareoff
        end
        subgraph OVE["OVE cluster · CUDN localnet vlan-A"]
            direction TB
            VC["vm-db01 (KubeVirt)<br/>10.x.y.22 · MAC 00:50:56:aa:bb:02<br/><i>gemigreerd, IP + MAC behouden</i>"]:::vm
        end
    end

    GW --- L2
    VA <-- "zelfde subnet, direct L2" --> VC
    VB -. "MTV warm migration<br/>(MAC + statisch IP behouden)" .-> VC

    classDef vmware stroke-width:1.5px
    classDef vmwareoff stroke-width:1.5px,stroke-dasharray:4 3
    classDef vm stroke-width:2px
    style L2 stroke-width:2px,stroke-dasharray:6 4
    style ESX stroke-dasharray:3 3
    style OVE stroke-width:1.5px
    linkStyle 2 stroke-width:2px
```

Gevolgen:
- **DNS, firewallregels, load balancer pools en applicatieconfig blijven ongewijzigd.** Dat is de kern van het brownfieldscenario.
- MTV neemt het **MAC-adres** standaard over. Reserveringen in DHCP en ARP caches blijven daardoor geldig.
- **Statische IP's:** in het plan van MTV zetten we `preserveStaticIPs: true`. virt-v2v vertaalt de netwerkconfiguratie naar de nieuwe virtio NIC. Voor Windows moeten VMware Tools draaien, zodat vCenter de IP-adressen kent.
- VM's uit hetzelfde subnet kunnen **per wave** migreren. Een "big bang" per VLAN is niet nodig.
- Vereisten aan de netwerkkant: VLAN trunk op de ToR naar de OVE nodes, MAC learning en geen port security die verhuizende MAC-adressen blokkeert. STP en BPDU guard stemmen we af met netwerkbeheer.

### 8.5 Voorbeeldconfiguratie (illustratief)

```yaml
# 1) NMState: koppel physnet 'vmnet' aan br-ex (per node-rol via policy)
apiVersion: nmstate.io/v1
kind: NodeNetworkConfigurationPolicy
metadata:
  name: br-ex-vmnet-mapping
spec:
  nodeSelector:
    node-role.kubernetes.io/worker: ""
  desiredState:
    ovn:
      bridge-mappings:
        - localnet: vmnet
          bridge: br-ex
          state: present
---
# 2) VM-netwerk = bestaande VMware-portgroup (VLAN <A>), geen IPAM
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: vlan-a
spec:
  namespaceSelector:
    matchExpressions:
      - key: kubernetes.io/metadata.name
        operator: In
        values: ["vm-wave01", "vm-prod-a"]
  network:
    topology: Localnet
    localnet:
      role: Secondary
      physicalNetworkName: vmnet
      vlan:
        mode: Access
        access:
          id: 123          # <-- bestaande VMware VLAN-ID
      ipam:
        mode: Disabled     # VM houdt eigen IP
```

---

## 9. Architectuur voor migratie (MTV warm migration)

### 9.1 Componenten
- **MTV operator** op elk doelcluster, uitgerold via een policy in ACM. De migratie draait lokaal op het doelcluster, zodat er geen data via de hub loopt.
- **Source provider:** vCenter van het betreffende DC (serviceaccount met minimale rechten voor MTV).
- **Image met VDDK:** zelf gebouwd met de VMware VDDK en opgeslagen in de interne registry. Dit is nodig voor de performance en voor warm migration (CBT).
- **NetworkMap:** portgroup in VMware → `ClusterUserDefinedNetwork` (1:1, zelfde VLAN).
- **StorageMap:** datastore in VMware → StorageClass (`ocs-storagecluster-ceph-rbd-virtualization` of de StorageClass van IBM SVC).
- **Plan** per wave: `warm: true`, `preserveStaticIPs: true`, target namespace en optioneel Ansible hooks vooraf en achteraf.

### 9.2 Verloop van een warm migration

```mermaid
%%{init: {'theme':'neutral','themeVariables':{'fontFamily':'Segoe UI, Helvetica, Arial','fontSize':'13px'}}}%%
sequenceDiagram
    autonumber
    actor Ops as Migratieteam
    participant VC as vCenter / ESXi
    participant MTV as MTV controller (doelcluster)
    participant IMP as Importer (CDI + VDDK)
    participant PVC as PVC (ODF / IBM SVC)
    participant VM as KubeVirt VM

    Ops->>MTV: Plan (warm, preserveStaticIPs) starten
    MTV->>VC: Validatie: CBT aan, geen RDM/shared disks, tools OK
    rect rgb(238, 244, 248)
    Note over VC,PVC: Precopy fase, bron VM blijft draaien
    MTV->>VC: Eerste snapshot (CBT)
    IMP->>VC: Volledige kopie van de disk via VDDK (:902 ESXi)
    IMP->>PVC: Schrijven naar PVC
    loop elk precopy interval (default 60 min)
        MTV->>VC: Volgende snapshot (CBT)
        IMP->>VC: Alleen gewijzigde blokken (delta via CBT)
        IMP->>PVC: Delta schrijven
    end
    end
    Ops->>MTV: Cutover (gepland tijdstip)
    rect rgb(255, 242, 230)
    Note over VC,VM: Cutover, downtimevenster
    MTV->>VC: Bron VM shutdown (guest)
    IMP->>VC: Laatste delta
    IMP->>PVC: Laatste delta schrijven
    MTV->>PVC: virt-v2v conversie (virtio drivers, IP configuratie, tools)
    MTV->>VM: VM aanmaken op CUDN vlan-X, zelfde MAC, starten
    end
    VM-->>Ops: VM up, zelfde IP, smoke test / applicatietest
    Note over VC: Bron VM blijft uit = optie voor rollback
```

### 9.3 Randvoorwaarden en beperkingen (te valideren in de POC)

| Onderwerp | Eis / aandachtspunt |
|---|---|
| CBT | `ctkEnabled` per VM (en per disk) aan. Bestaande snapshots vooraf opruimen. |
| Disks | Geen RDM, geen *independent* disks, geen multi-writer/shared disks (bijv. MSCS/Oracle RAC): die migreren cold of krijgen een apart scenario. |
| Guest OS | Ondersteund door virt-v2v en OVE (RHEL 7, 8, 9 en 10, Windows Server 2016+). Overige OS'en vooraf testen. |
| Firmware | BIOS en UEFI (incl. Secure Boot) worden overgenomen. vTPM/encrypted VM's apart beoordelen. |
| Netwerk | MTV pods bereiken vCenter :443 en ESXi :902. Optioneel een aparte *migration network* op ESXi. |
| Doorlooptijd | De initiële kopie hangt af van de bandbreedte tussen ESXi en OVE. Duur van de cutover ≈ laatste delta + conversie met virt-v2v (meestal minuten). |
| Na migratie | `qemu-guest-agent` installeren, VMware Tools verwijderen (Windows: virt-v2v/firstboot), agents voor monitoring controleren. Backup: VM-level backup op VMware (Commvault VSA) voor deze VM stoppen, VM opnemen in een OADP `Schedule` en de eerste backup direct na de cutover laten lopen. Commvault in-guest agents (bestanden/databases) blijven werken, omdat hostname en IP gelijk blijven. |
| Rollback | De nieuwe VM stoppen en de bron VM aanzetten. Wijzigingen na de cutover gaan dan verloren (geen reverse sync). |

---

## 10. Beschikbaarheid: HA binnen DC, DR tussen DC's

### 10.1 HA binnen één DC

| Laag | Maatregel |
|---|---|
| Control plane | 3 control plane nodes, verdeeld over 3 racks / stroomgroepen |
| Compute | N+1 workers. Live migration bij onderhoud (drain) en upgrades. `evictionStrategy: LiveMigrate` |
| Uitval node | **Node Health Check** + **Fence Agents Remediation** (fencing via IPMI/Redfish op de BMC) of Self Node Remediation. VM's met `runStrategy: Always` herstarten automatisch op een andere node |
| Netwerk | LACP bonds over een MLAG paar ToR switches. Dubbele uplinks |
| Storage A | Ceph replica 3, failure domain rack, automatische rebuild |
| Storage B | SVC I/O group (2 nodes), dubbele FC fabrics, multipath |
| Workload | Anti-affinity voor geclusterde applicaties. Descheduler (profiel voor KubeVirt) voor balans |

### 10.2 DR tussen NLASD2 en NLRT2

Een stretched cluster is zonder derde locatie niet mogelijk (quorum van etcd). Daarom draait elke DC eigen clusters. Per bouwblok:

```mermaid
%%{init: {'theme':'neutral','themeVariables':{'fontFamily':'Segoe UI, Helvetica, Arial','fontSize':'13px'}}}%%
flowchart LR
    subgraph A["NLASD2 (primair)"]
        direction TB
        HA1["ovehci01 · ODF"]:::spoke
        SA1["ovesan01 · IBM CSI"]:::spoke
        SV1[("SVC NLASD2")]:::storage
        SA1 --- SV1
    end
    subgraph B["NLRT2 (DR)"]
        direction TB
        HA2["ovehci01 · ODF"]:::spoke
        SA2["ovesan01 · IBM CSI"]:::spoke
        SV2[("SVC NLRT2")]:::storage
        SA2 --- SV2
    end
    GIT[("Git<br/>definities van VM's, NAD's, policies")]:::ext
    S3A[("Cloudian S3<br/>NLASD2")]:::storage
    S3B[("Cloudian S3<br/>NLRT2")]:::storage

    HA1 -- "OADP backup<br/>(Data Mover)" --> S3A
    SA1 -- "OADP backup" --> S3A
    S3A -. "Cloudian replicatie" .-> S3B
    S3B -- "OADP restore" --> HA2
    HA1 <-. "optie: ODF Regional-DR<br/>(Advanced + 1 DR hub)" .-> HA2
    SV1 <== "SVC replicatie<br/>(CSI VolumeReplication)" ==> SV2
    GIT --> HA1 & HA2 & SA1 & SA2

    classDef spoke stroke-width:2px
    classDef storage stroke-width:2px
    classDef ext stroke-width:1.5px
    style A stroke-width:2px,stroke-dasharray:6 4
    style B stroke-width:2px,stroke-dasharray:6 4
    linkStyle 2,3,5 stroke-width:2px
    linkStyle 6 stroke-width:2px
    linkStyle 7 stroke-width:3px
```

| Bouwblok | Methode voor DR (advies POC) | Indicatie RPO / RTO | Optie / doorgroei |
|---|---|---|---|
| A: HCI | **OADP backup → restore** in het DR cluster. Backups (CSI snapshot + Data Mover) staan in de Cloudian object store en worden naar NLRT2 gerepliceerd. Het DR cluster leest de bucket in NLRT2 (`BackupStorageLocation` read-only). Definities van VM's en netwerken staan ook in Git | RPO = backupinterval (uren). RTO = restoretijd | **ODF Regional-DR** (async RBD mirroring, ACM DRPolicy, RPO minuten). Vereist ODF Advanced en één ACM hub die beide clusters beheert (ADR05) |
| B: SAN | **SVC replicatie** (Global Mirror met change volumes / policy-based replication) aangestuurd via de IBM CSI (`VolumeReplication`). Failover via runbook/GitOps | RPO minuten. RTO = promote + start van de VM's | SVC HyperSwap (vereist IP quorum op een derde locatie) |

**Netwerk bij DR:** behoud van IP bij failover kan alleen als de VLAN's van de VM's tussen de DC's gestretcht zijn of als het subnet naar NLRT2 kan worden omgerouteerd. Anders horen nieuwe IP-adressen en een wijziging in DNS in het runbook voor DR. → **Open punt O04.**

**Hubs en DR:** een cluster wordt door één ACM hub beheerd. Omdat elke DC zijn eigen hub heeft, gebruikt de basisinrichting voor DR geen orkestratie door ACM (Ramen). ODF Regional-DR kan pas als we één DR hub aanwijzen (backup en restore van de hub, actief/passief). Dat raakt principe P4 en leggen we vast als beslispunt.

### 10.3 Testscenario voor DR (POC)
1. Een set VM's (Linux en Windows, statisch IP) draait in NLASD2 op beide bouwblokken.
2. Bouwblok B: replicatie actief en *in sync*. Bouwblok A: recente OADP backup aanwezig en gerepliceerd naar de bucket in NLRT2.
3. Gesimuleerde uitval van NLASD2 (spoke clusters uit of netwerkisolatie).
4. Bouwblok B: volumes in NLRT2 *promoten*, VM's via GitOps aanmaken met de gerepliceerde PVC's. Bouwblok A: OADP `Restore` in NLRT2 vanuit de gerepliceerde bucket.
5. RPO en RTO meten. Failback beschrijven en uitvoeren.

### 10.4 Variant: stretched cluster (alleen als er een derde locatie is)
Is er een derde locatie met lage latency (bijv. al in gebruik voor het SVC IP quorum), dan kan bouwblok B als **stretched cluster** worden uitgevoerd: één control plane node per locatie en HyperSwap volumes op de SVC. Dat geeft HA over de DC's heen (RPO 0, automatische restart van VM's). Daarvoor zijn metingen van de latency (etcd: liefst < 5 ms RTT) en een supportcheck bij Red Hat en IBM nodig. Deze variant zit niet in de basisscope van de POC.

### 10.5 Backup en restore: OADP voor VM's en volumes, Commvault in-guest

Backup van VM's en volumes doen we met **OADP** (*OpenShift API for Data Protection*, gebaseerd op Velero), dat in de OpenShift/OVE subscription zit. Commvault gebruiken we **niet** op platformniveau (geen Kubernetes/KubeVirt integratie, geen access node). Commvault blijft alleen **binnen de VM's** voor bestanden en databases, met de agents die er bij brownfield al op staan.

| Laag | Tool | Wat | Herstel |
|---|---|---|---|
| VM en volume | **OADP** (Velero + plugins `kubevirt`, `csi`, `openshift`) | VM definitie (`VirtualMachine`, `DataVolume`, PVC's, NAD-referenties) + inhoud van de disks via CSI snapshot en Data Mover (Kopia) naar Cloudian (S3) | Volledige VM, losse disk (PVC), naar dezelfde of een andere namespace, of naar het DR cluster |
| Bestanden en databases in de VM | **Commvault** in-guest agents (bestaand) | Bestanden, SQL Server, PostgreSQL, etc. applicatieconsistent | Bestand, database, point-in-time (logs) |
| Platform/config | Git (GitOps) + ACM backup op de hub | Clusters, policies, netwerken, MTV plannen | Opnieuw uitrollen vanuit Git |

**Ontwerpkeuzes OADP**
- **Uitrol:** OADP operator en `DataProtectionApplication` per spoke via een ACM policy (`policies/backup-oadp/`). Backupschema's als `Schedule` CR's per namespace of label (bijv. `backup-policy: daily`), ook in Git.
- **Snapshots:** bouwblok A via `VolumeSnapshotClass` van ODF RBD, bouwblok B via de `VolumeSnapshotClass` van IBM CSI (FlashCopy). Snapshots blijven niet op het cluster staan: de **Data Mover** kopieert ze naar de Cloudian object store. Zo staat de backup buiten het storagesysteem dat hij beschermt.
- **Consistentie:** met `qemu-guest-agent` worden de filesystems tijdens de snapshot bevroren (fsfreeze, VSS op Windows). Zonder guest agent is de backup *crash consistent*. Databases krijgen hun applicatieconsistente backup via Commvault in-guest.
- **Backupdoel:** de bestaande externe **Cloudian HyperStore** object store (S3 API). Per spoke cluster een eigen bucket (bijv. `oadp-ovehci01-nlasd2`) met een eigen access key, zodat clusters elkaars backups niet kunnen wijzigen. De data moet ook in de andere DC staan (off-site kopie en basis voor DR van bouwblok A): via een storage policy van Cloudian over beide DC's of via bucket replicatie (CRR) naar NLRT2. → **Open punt O10.**
- **Configuratie in OADP:** `BackupStorageLocation` met provider `aws`, `s3Url` naar het Cloudian endpoint, `s3ForcePathStyle: "true"`, een `region` zoals in Cloudian ingesteld en het CA certificaat (`caCert`) als het endpoint een intern certificaat heeft. Controleren of Cloudian de checksums van de nieuwere AWS SDK in OADP accepteert. Zo niet, dan `checksumAlgorithm: ""` in de BSL zetten.
- **Immutability:** Object Lock op de bucket als bescherming tegen ransomware. De retentie van de lock moet passen bij de TTL van de backups en het onderhoud van de Kopia repository (die verwijdert oude objecten). In de POC testen welke modus (governance of compliance) en welke termijn werkt.
- **Retentie:** bijv. dagelijks 14 dagen, wekelijks 8 weken (af te stemmen met het huidige backupbeleid). Kopia doet deduplicatie en encryptie aan de bron.
- **Self-service:** beheerders van VM's mogen eventueel zelf `Backup`/`Restore` aanmaken in hun eigen namespace (OADP self-service, `NonAdminBackup`). Voor de POC alleen platformbeheer.

**Wat OADP niet doet:** restore op bestandsniveau in de VM (dat is Commvault in-guest) en centrale rapportage over alle clusters zoals Commvault die heeft. Rapportage en alerting halen we uit de Velero metrics via OpenShift monitoring en ACM Observability.

---

## 11. Gedeelde diensten en firewallflows

### 11.1 Overzicht (in de stijl van de bestaande LLD)

```mermaid
%%{init: {'theme':'neutral','themeVariables':{'fontFamily':'Segoe UI, Helvetica, Arial','fontSize':'12px'}}}%%
flowchart LR
    subgraph MGT["&lt;dc&gt;.mgt.infra.cncp.nl"]
        direction TB
        HUB["HUB<br/>ACM · CIM · image-service<br/>API VIP / ING VIP"]:::hub
    end

    subgraph WL["wl.infra.cncp.nl · OVE spokes"]
        direction TB
        CPN["control plane<br/>API VIP :6443"]:::spoke
        DPN["data plane / workers<br/>ING VIP :443"]:::spoke
        VMS["Virtual Machines<br/>(bestaande VLAN's)"]:::vm
    end

    BMCN["BMC / OOB"]:::oob
    VCN["vCenter / ESXi<br/>(bron)"]:::vmware
    FW{{"Firewall"}}:::fw

    subgraph EXT["External services"]
        direction TB
        ADDS["ADDS / SmartXs<br/>DNS · NTP · LDAP"]:::ext
        PRX["Infra Proxy<br/>registry.redhat.io / quay.io"]:::ext
        CVB["Commvault Backup<br/>(in-guest agents)"]:::ext
        S3["Cloudian HyperStore S3<br/>(OADP backups)"]:::ext
        SATS["Satellite"]:::ext
        SVCM["IBM SVC mgmt"]:::ext
    end

    HUB -- ":443 Redfish" --> BMCN
    BMCN -- ":443 virtual media ISO" --> HUB
    CPN -- ":443 agent / klusterlet" --> HUB
    HUB -- ":6443" --> CPN
    CPN & DPN --> FW
    FW -- ":53, 853, 123, 389, 636" --> ADDS
    FW -- ":3128/:8080 proxy" --> PRX
    VMS -- ":8400, 8403 (bestaand)" --> CVB
    VMS -- ":443 registratie RHEL" --> SATS
    DPN -- ":443 / :22" --> SVCM
    DPN -- ":443 vCenter · :902 ESXi (VDDK)" --> VCN
    DPN -- ":443 S3 API (OADP)" --> S3

    classDef hub stroke-width:2px
    classDef spoke stroke-width:2px
    classDef vm stroke-width:2px
    classDef ext stroke-width:1.5px
    classDef oob stroke-width:1.5px
    classDef vmware stroke-dasharray:4 3
    style MGT stroke-width:2px,stroke-dasharray:6 4
    style WL stroke-width:2px,stroke-dasharray:6 4
    style EXT stroke-dasharray:3 3
    linkStyle 0,1,2,3 stroke-width:1.5px
    linkStyle 11 stroke-width:1.5px
```

### 11.2 Firewallmatrix (nieuw t.o.v. de huidige LLD)

| # | Bron | Doel | Poort(en) | Doel van de flow |
|---|---|---|---|---|
| F01 | Hub (BMO) | OOB netwerk (BMC) van de spokes | TCP 443 | Redfish power management en virtual media |
| F02 | BMC/OOB | Hub ingress (image-service route) | TCP 443 (soms 80, afhankelijk van BMC) | Discovery ISO ophalen |
| F03 | Spoke nodes (machine network) | Hub ingress | TCP 443 | Assisted agent, klusterlet, observability |
| F04 | Hub | Spoke API VIP | TCP 6443 | Clusterbeheer / import |
| F05 | Spoke nodes | ADDS / SmartXs | 53, 853, 123, 389, 636 | DNS, NTP, authenticatie via LDAP(S) |
| F06 | Spoke nodes | Infra Proxy | proxypoort (bestaand) | Images, updates, telemetry |
| F07 | Spoke (MTV pods) | vCenter | TCP 443 | Inventaris, snapshots, CBT |
| F08 | Spoke (MTV pods) | ESXi hosts (mgmt of migration vmk) | TCP 902 | Disktransfer via VDDK/NBD |
| F09 | Spoke nodes (bouwblok B) | Management IP van de SVC | TCP 443, 22 | IBM CSI / Host Definer |
| F10 | VM's (Commvault in-guest agents) | Commvault CommServe / MediaAgents | 8400, 8403 (bestaand) | Backup van bestanden en databases in de VM. Bestaande regels blijven geldig doordat IP behouden blijft. Geen flow vanaf de spoke nodes nodig |
| F11 | RHEL VM's | Satellite | TCP 443 | Registratie, content |
| F12 | Beheerders | Spoke API / console | TCP 6443, 443 | Beheer (via bestaande beheerroute/VPN) |
| F13 | SVC NLASD2 | SVC NLRT2 | Replicatie over IP of FC ISL (poorten van IBM) | Volumereplicatie voor DR |
| F14 | ODF NLASD2 | ODF NLRT2 (alleen bij RDR) | TCP 3300, 6789, 6800 t/m 7300 (via Submariner/GlobalNet of routed) | RBD mirroring (optie) |
| F15 | Spoke nodes (OADP / Data Mover pods) | Cloudian S3 endpoint eigen DC (en NLRT2 voor DR restore) | TCP 443 (of de S3 poort van Cloudian, bijv. 80/443 of 18080/18443 bij geen load balancer) | Backup en restore van VM's en volumes |
| F16 | Cloudian NLASD2 | Cloudian NLRT2 | Interne poorten van Cloudian (bestaand als het één cluster over beide DC's is) | Replicatie van de backups tussen de DC's |

---

## 12. Security & operations

| Domein | Invulling |
|---|---|
| Identiteit | OAuth via ADDS (LDAP/LDAPS), RBAC groepen per rol (platform, beheer van VM's, alleen lezen). Beheerders van VM's krijgen rechten per namespace (`kubevirt.io:admin/edit`) |
| Multitenancy | Namespaces per applicatie/team. CUDN alleen beschikbaar in de toegestane namespaces (namespaceSelector) |
| Netwerksegmentatie | Bestaande firewall blijft leidend voor verkeer van VM's (zelfde L2). Optioneel `MultiNetworkPolicy` op localnet |
| Compliance | ACM Governance + Compliance Operator (profiel CIS). Policies vanaf de hub |
| Encryptie | ODF encryption at rest voor het hele cluster (Essentials). Per PV met KMS alleen met Advanced. SVC: encryptie op arrayniveau |
| Backup | **OADP** voor VM's en volumes (CSI snapshot + Data Mover naar de Cloudian object store, gerepliceerd naar de andere DC). **Commvault** alleen in-guest voor bestanden en databases (bestaande agents). Zie §10.5 |
| Monitoring | OpenShift monitoring + ACM Observability op de hub. Dashboards voor KubeVirt. Alerting naar de bestaande monitoringketen |
| Lifecycle | Upgrades via TALM/ACM per cluster (canary: eerst NLRT2/DR, dan NLASD2). Upgradepaden van EUS naar EUS voor productie |
| Licenties guests | RHEL guests via Satellite. Windows guests via de bestaande licenties van Microsoft (datacenterlicentie per host controleren) |

---

## 13. Aanpak van de POC, testcases en succescriteria

### 13.1 Fasering (indicatief)

```mermaid
%%{init: {'theme':'neutral','themeVariables':{'fontFamily':'Segoe UI, Helvetica, Arial','fontSize':'13px'}}}%%
gantt
    title POC OpenShift Virtualization · indicatieve planning
    dateFormat  YYYY-MM-DD
    axisFormat  %d-%m
    %% Kerstvakantie 21-12 t/m 03-01: geen werkzaamheden
    excludes    2026-12-21, 2026-12-22, 2026-12-23, 2026-12-24, 2026-12-25, 2026-12-26, 2026-12-27, 2026-12-28, 2026-12-29, 2026-12-30, 2026-12-31, 2027-01-01, 2027-01-02, 2027-01-03
    section Fase 0 · Voorbereiding
    Hardware, racking, bekabeling, zoning      :f0a, 2026-12-07, 15d
    Netwerk (VLAN's, trunks, OOB, firewall)    :f0b, 2026-12-07, 15d
    Hub · CIM, BMO, SiteConfig, TALM           :f0c, 2026-12-14, 10d
    section Fase 1 · NLASD2 bouwblokken
    ZTP ovehci01 + ODF                         :f1a, after f0a f0c, 5d
    ZTP ovesan01 + IBM CSI                     :f1b, after f0a f0c, 5d
    Tests storage en HA (TC2x, TC3x, TC40..42)   :f1c, after f1a f1b, 10d
    section Fase 2 · Migratie
    MTV, VDDK, network/storage maps            :f2a, after f1a f1b, 4d
    Warm migrations Linux / Windows (TC1x)    :crit, f2b, after f2a, 10d
    section Fase 3 · NLRT2 & DR
    ZTP NLRT2 clusters                         :f3a, after f1c, 5d
    Tests backup (TC51, TC55, TC56)           :f2c, after f2b, 5d
    Tests DR (TC43..45)                       :crit, f3b, after f3a f2b, 8d
    section Fase 4 · Afronding
    Rapportage, go/no-go advies                :f4, after f3b, 5d
```

> Fase 0 start in de week van 7 december 2026. De kerstvakantie (21 december 2026 t/m 3 januari 2027) is uit de planning gehaald: in die twee weken staan geen werkzaamheden gepland en lopende taken schuiven automatisch op.

### 13.2 Testcases

| ID | Categorie | Test | Acceptatiecriterium |
|---|---|---|---|
| TC01 | Provisioning | `ovehci01` uitrollen vanaf hub NLASD2 via ClusterInstance (ZTP) | Cluster ready zonder handmatige stappen. Policies Compliant |
| TC02 | Provisioning | `ovesan01` uitrollen idem, incl. multipath en IBM CSI via policy | Idem. Hosts op de SVC automatisch aangemaakt (Host Definer) |
| TC03 | Provisioning | Node toevoegen en verwijderen (scale out/in) via Git | Node in < 2 uur toegevoegd, zonder workloadimpact |
| TC10 | Migratie | Cold migration Linux VM (statisch IP) | VM up, zelfde IP/MAC, applicatie werkt |
| TC11 | Migratie | **Warm** migration Linux VM (statisch IP, meerdere disks) | Downtime < norm, zelfde IP/MAC, data consistent |
| TC12 | Migratie | **Warm** migration Windows Server (statisch IP) | Idem. Virtio drivers actief, IP behouden |
| TC13 | Migratie | Migratie van een VM met reservering in DHCP | Zelfde IP doordat de MAC behouden blijft |
| TC14 | Migratie | Gemengd subnet: VM op VMware ↔ VM op OVE communiceren | Connectiviteit op L2, geen problemen met ARP/MAC |
| TC15 | Migratie | Batch van 10 VM's parallel (warm) | Doorlooptijd/throughput gemeten. vSphere (bron) niet overbelast |
| TC16 | Migratie | Rollback naar VMware | Bron VM binnen 15 min weer actief |
| TC17 | Migratie | (Optie) storage copy offload op SVC | Kopietijd vergeleken met VDDK |
| TC20 | Storage A | Benchmark met fio in VM (4k random r/w, 64k seq) op ODF RBD | Resultaat gedocumenteerd t.o.v. huidige baseline van vSAN/datastore |
| TC21 | Storage A | Live migration onder I/O load | Geen I/O errors, migratietijd gemeten |
| TC22 | Storage A | Uitval van 1 HCI node (power off) | Ceph degraded → recovery. VM's herstart via NHC/FAR |
| TC23 | Storage A | Uitval van 1 NVMe device | OSD out, rebuild, geen dataverlies |
| TC24 | Storage A | Snapshot/restore en clone van een VM | Functioneel en binnen verwachte tijd |
| TC30 | Storage B | RWX Block PVC via IBM CSI + StorageProfile | PVC bound, VM start |
| TC31 | Storage B | Live migration tussen SAN nodes | Geslaagd onder I/O load |
| TC32 | Storage B | Fabric A uitzetten tijdens I/O | Multipath failover, geen I/O errors |
| TC33 | Storage B | Snapshot/clone met FlashCopy via VolumeSnapshot | Functioneel |
| TC34 | Storage B | Benchmark met fio | Gedocumenteerd t.o.v. baseline van VMware op dezelfde SVC |
| TC35 | Storage B | Volume expansion online | VM ziet de nieuwe grootte |
| TC40 | HA | Node drain (onderhoud) | Alle VM's live gemigreerd, zero downtime |
| TC41 | HA | Clusterupgrade (z-stream) | VM's blijven beschikbaar (live migration) |
| TC42 | HA | Uitval van 1 ToR switch | Bond failover, geen impact op VM's |
| TC43 | DR | Bouwblok B: SVC replicatie failover naar NLRT2 | RPO/RTO gemeten, VM's up |
| TC44 | DR | Bouwblok A: OADP restore naar NLRT2 vanuit de gerepliceerde bucket | RPO/RTO gemeten, VM's up met zelfde IP/MAC (afh. van O04) |
| TC45 | DR | Failback naar NLASD2 | Gedocumenteerd en uitgevoerd |
| TC50 | Integratie | Login via ADDS, RBAC rollen | Werkt per rol |
| TC51 | Backup | OADP backup en restore van een VM op beide bouwblokken: volledige VM, losse disk en restore naar een andere namespace | Geslaagd, data consistent (met guest agent), duur gemeten |
| TC52 | Integratie | Registratie van RHEL VM's via Satellite na migratie | Geslaagd |
| TC53 | Integratie | Monitoring/alerting naar de bestaande keten | Alerts komen aan |
| TC54 | Integratie | Egress via Infra Proxy (images, updates) | Geen directe internettoegang nodig |
| TC55 | Backup | Commvault in-guest agents na migratie: backup en restore van een bestand en een database (Linux en Windows) | Agents werken zonder herregistratie, restore geslaagd |
| TC56 | Backup | OADP Schedule en retentie via GitOps, alert bij mislukte backup | Backups volgens schema, verlopen backups opgeruimd, alert komt aan |

### 13.3 Criteria voor go/no-go
- Alle **must**-testcases (TC01, 02, 11, 12, 14, 21, 22, 30, 31, 32, 40, 43, 44, 51, 55) zijn geslaagd.
- De downtime bij de cutover van een warm migration blijft binnen de afgesproken norm.
- Storageperformance is minimaal gelijkwaardig aan de huidige baseline van VMware voor de representatieve workloads.
- Supportbaarheid is per laag bevestigd (Red Hat en IBM) voor de gekozen versies.

---

## 14. Hardware en licenties (indicatie BOM)

### 14.1 Nodeprofielen (POC, per cluster)

| Rol | Aantal | CPU | RAM | Disk | Netwerk |
|---|---|---|---|---|---|
| Control plane | 3 | 1 socket, ≥ 16 cores | 64 tot 96 GB | 2× SSD/M.2 RAID1 (boot, etcd minimaal op NVMe niveau) | 2× 25G (bond0) + BMC |
| HCI worker (A) | 3 (min), 4 (advies) | 2 sockets, ≥ 32 cores totaal | ≥ 512 GB | 2× M.2 boot + ≥ 4× NVMe (OSD) | 2× 25G (bond0) + 2× 25/100G (bond1) + BMC |
| SAN worker (B) | 3 | 2 sockets, ≥ 32 cores totaal | ≥ 512 GB | 2× M.2 boot | 2× 25G (bond0) + 2× 25G (bond1) + 2× FC 32G + BMC |

> Kostenbesparing voor de POC: het DR cluster in NLRT2 kan als **compact cluster van 3 nodes** (control plane + workload + ODF op dezelfde nodes) worden gebouwd. Voor productie houden we dedicated control plane nodes aan.

### 14.2 Licenties / subscriptions

| Item | Toelichting |
|---|---|
| Red Hat OpenShift Virtualization Engine (OVE) | Per socket bare metal. Workloads met alleen VM's. Controleren of control plane nodes meetellen |
| Red Hat OpenShift Data Foundation (Essentials) | Bouwblok A, per 2 cores op de storage/HCI nodes. Advanced alleen bij RDR/KMS |
| Red Hat ACM | Bestaande licentie op de hub, uitbreiden voor managed bare metal spokes (ACM for Virtualization controleren) |
| IBM Block Storage CSI driver | Kosteloos, support via het bestaande supportcontract voor IBM SVC (bevestigen) |
| MTV | Inbegrepen in OpenShift/OVE |
| VMware VDDK | Download via Broadcom, alleen voor migratie |
| OADP | Inbegrepen in de OpenShift/OVE subscription (bevestigen voor OVE) |
| Cloudian HyperStore | Bestaande dienst. Extra capaciteit voor OADP backups (+ kopie in de andere DC) en eventuele licentie op capaciteit afstemmen met de beheerder van Cloudian |
| Commvault | Bestaand. Alleen in-guest agents (bestanden/databases). Geen licentie voor Kubernetes/KubeVirt nodig. VSA-licenties voor VMware vervallen na migratie |

---

## 15. Architectuurbeslissingen (ADR's)

| ADR | Beslissing | Alternatieven | Motivatie | Status |
|---|---|---|---|---|
| ADR01 | Bare metal clusters inspoelen via de bestaande hub per DC (CIM + SiteConfig, Redfish virtual media) | Nieuwe hubs, standalone agent based install | Hergebruik, GitOps, consistent met het huidige beheer | Voorstel |
| ADR02 | OVE als subscriptionmodel | OCP / OPP | Laagste kosten voor workloads met alleen VM's | Voorstel |
| ADR03 | Aparte clusters per bouwblok | Eén cluster met twee node pools voor storage | Isolatie van failure domains, eenvoud, zuivere vergelijking in de POC | Voorstel (heroverwegen voor productie) |
| ADR04 | Storage voor HCI: ODF internal mode (Essentials) | Portworx, LINBIT, IBM Fusion DF | Support van Red Hat, native integratie, laagste kosten met support | Voorstel |
| ADR05 | DR tussen DC's voor bouwblok A: backup en restore (OADP, backups op Cloudian, gerepliceerd tussen de DC's). ODF RDR als optie | ODF Regional-DR (Advanced + één DR hub) | Kosten en principe P4 (hub per DC) | **Beslispunt** |
| ADR06 | DR tussen DC's voor bouwblok B: SVC replicatie via de CSI | HyperSwap stretched | Geen derde locatie nodig, RPO minuten | Voorstel |
| ADR07 | Netwerk voor VM's via OVN localnet (CUDN) op br-ex, geen IPAM | Linux bridge NAD op een aparte bond, SR-IOV | Strategische richting van Red Hat, minder NIC's, ondersteunt behoud van IP | Voorstel |
| ADR08 | Gescheiden bond voor storage en live migration | Alles op één bond met VLAN's | Voorspelbare performance, geen contention met verkeer van VM's | Voorstel |
| ADR09 | MTV draait op elk doelcluster | MTV centraal op de hub | Datapad lokaal, geen bottleneck op de hub | Voorstel |
| ADR10 | Backup van VM's en volumes met OADP. Commvault alleen in-guest (bestanden en databases) | Commvault voor OpenShift/KubeVirt (access node, CSI snapshots), andere Kubernetes backup (bijv. Kasten, Trilio) | Inbegrepen in de subscription, support van Red Hat, native in OpenShift en GitOps, geen extra licentie. Commvault in-guest blijft voor applicatieconsistentie en restore op bestandsniveau | Voorstel |

---

## 16. Risico's en open punten

### 16.1 Risico's

| # | Risico | Impact | Mitigatie |
|---|---|---|---|
| R01 | Hubs draaien op VMware, dat zelf wordt uitgefaseerd | Hoog (op termijn) | Doelplatform voor de hubs bepalen (bijv. compact bare metal hub of hub op OVE). Backup en restore van de ACM hub testen |
| R02 | IBM CSI ondersteunt niet alle benodigde features (RWX block, replicatie) op de huidige firmware van de SVC | Hoog voor bouwblok B | Compatibiliteitsmatrix CSI ↔ Spectrum Virtualize vooraf toetsen. Upgrade van de firmware inplannen |
| R03 | Stretched VLAN's tussen VMware en OVE worden niet toegestaan, of STP of port security blokkeert verhuizing van MAC-adressen | Hoog voor behoud van IP | Vroeg afstemmen met netwerkbeheer. TC14 als eerste migratietest |
| R04 | VM's zonder CBT of met RDM/shared disks | Middel | Inventarisatie (validatie door MTV) vooraf. Cold of apart scenario |
| R05 | Doorlooptijd initiële kopie (bandbreedte ESXi ↔ OVE) | Middel | Aparte VMkernel voor migratie en paden van 25G. Copy offload testen op SAN |
| R06 | Overhead van Ceph op HCI nodes vermindert de capaciteit voor VM's | Middel | Sizing met de ODF sizing tool. Reservering in KubeletConfig |
| R07 | Licentiemodel (OVE/ODF/ACM) wijkt af van de aannames | Middel | Vroeg toetsen met het Red Hat account team |
| R08 | Kennis en operationele modellen (beheer van VM's via Kubernetes) | Middel | Training (DO316), runbooks, werkwijze vanuit de console voor beheerders van VM's |
| R09 | OADP mist centrale rapportage en restore op bestandsniveau. Backupteam werkt met twee tools | Middel | Bestandsrestore via Commvault in-guest. Alerting via Velero metrics en ACM Observability. Runbooks en rollen (platform vs. backupteam) vastleggen |
| R10 | Backupwindow en duur van de Data Mover bij grote VM's (volledige kopie per snapshot, incrementeel via Kopia) | Middel | Doorloop meten in TC51. Schema's spreiden. Bandbreedte naar Cloudian dimensioneren |

### 16.2 Open punten

| # | Vraag | Eigenaar |
|---|---|---|
| O01 | Is er een derde locatie (bijv. SVC IP quorum) met voldoende lage latency voor een eventuele stretched variant? | Infra / netwerk |
| O02 | Zijn de SVC's in NLASD2 en NLRT2 gescheiden systemen of één HyperSwap cluster? Welke replicatie is gelicenseerd? | Storage |
| O03 | Welke firmware op de SVC en welke versie van IBM CSI? Is RWX block bevestigd? | Storage / IBM |
| O04 | Zijn de VLAN's van de VM's gestretcht tussen de DC's (bepalend voor behoud van IP bij DR)? | Netwerk |
| O05 | Welke servers zijn beschikbaar voor de POC (vendor, ondersteuning voor Redfish virtual media, typen NIC en HBA)? | Infra |
| O06 | Wat is de norm voor downtime per applicatieklasse voor de cutover? | Business / app owners |
| O07 | Welke representatieve VM's voor de POC (OS, grootte, disks, statisch/DHCP)? | Migratieteam |
| O08 | Heeft de hub ACM of alleen MCE? Valt de licentie voor extra managed clusters binnen het contract? | Platform |
| O09 | Wordt de clusternaamgeving `ocp<code>01.c<code>.wl.infra.cncp.nl` aangehouden of komt er een aparte conventie voor OVE? | Architectuur |
| O10 | Cloudian: is het één cluster over beide DC's (storage policy) of een cluster per DC (CRR)? Is Object Lock beschikbaar? Welke endpoints, capaciteit en retentie, en wie maakt de buckets en keys aan? | Backup / storage (Cloudian) |
| O11 | Is OADP inbegrepen in de OVE subscription en ondersteund voor IBM CSI (FlashCopy) snapshots met de Data Mover? Hoe kijkt Red Hat aan tegen support met Cloudian als S3 compatible doel? | Platform / Red Hat |

---

## 17. Bijlage: legenda & referenties

### 17.1 Legenda diagrammen

| Vorm / lijn | Betekenis |
|---|---|
| Rechthoek, dikke rand | Hub / management, OVE spoke / node, VM / klantnetwerk |
| Rechthoek, dunne rand | Externe dienst, OOB / FC fabric |
| Rechthoek, gestippelde rand | VMware (bron) |
| Cilinder | Storage (pool, SVC, Git repository) |
| Zeshoek | Firewall / switch |
| Doorgetrokken lijn | Management / control |
| Dikke lijn (`==>`) | Storage / FC pad |
| Gestippelde lijn | Optioneel of asynchroon (migratie, replicatie voor DR, backup) |

### 17.2 Referenties
- Red Hat: *OpenShift Virtualization Architecture Guide v1.0.0* (in deze map)
- Huidige LLD: `lld-workload-template-nlasd2_v5.3.svg`, `lld-workload-template-nlrt2_v5.3.svg`
- Red Hat docs: OpenShift Virtualization; Migration Toolkit for Virtualization (warm migration, `preserveStaticIPs`, storage copy offload)
- Red Hat docs: ACM / MCE: Central Infrastructure Management, SiteConfig operator, TALM; ODF: Regional-DR & Metro-DR
- Red Hat docs: OVN-Kubernetes: `ClusterUserDefinedNetwork` met topologie localnet; NMState
- Red Hat docs: OADP: backup en restore van virtual machines (KubeVirt plugin, Data Mover / Kopia)
- IBM docs: IBM Block Storage CSI driver (Spectrum Virtualize / SVC): RWX block, Host Definer, volume replication
- Red Hat Ecosystem Catalog: gecertificeerde storage operators (IBM Block CSI, Portworx, LINBIT)
