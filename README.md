# LocSP

**LocSP** è un'applicazione nativa iOS (SwiftUI) per la **simulazione della posizione GPS** direttamente sul dispositivo, basata sul servizio ufficiale Apple DVT `LocationSimulation` (lo stesso utilizzato da Xcode) e sullo stack di pairing e comunicazione **Minimuxer + `idevice` (Rust FFI)** adottato da **SideStore**.

Dopo il pairing iniziale, LocSP funziona interamente **on-device senza computer**, sia in **Wi-Fi** sia su **Dati Mobili (4G/5G)**.

---

## Caratteristiche principali

- **100% nativo on-device**: nessuna dipendenza da server desktop o script Python esterni; comunicazione diretta via `Minimuxer` e `IDevice.xcframework` compilato con supporto `location_simulation`.
- **Stesso metodo di pairing di SideStore**:
  - Supporto completo per file **RemotePairing** (`.rppairing` / `.plist`) e **Lockdown** (`.mobiledevicepairing`).
  - Selezione automatica del protocollo con fallback intelligente (`Automatico (SideStore)`).
  - Supporto al **Pairing Wireless** tramite Bonjour (`_remotepairing-pairable-host._tcp.`).
- **Rilevamento automatico porta Bonjour**: risolve dinamicamente la porta di `remotepairingd` (`_remotepairing._tcp.`) quando iOS la sposta dalla porta predefinita `49152`.
- **Supporto Wi-Fi e Dati Mobili (4G/5G)**:
  - **Tunnel Integrato LocSP (`LocSPTunnel.appex`)**: estensione `NEPacketTunnelProvider` incorporata direttamente nell'app (stesso meccanismo di loopback IPv4 di LocalDevVPN, nessuna app VPN esterna richiesta con account Developer/certificato).
  - **WireGuard + EMProxy integrato**: server `EMProxy` su `127.0.0.1:51820` con handshake automatico e riavvio automatico al rientro in primo piano, ideale con Apple ID gratuito su SideStore e l'app ufficiale WireGuard da App Store.
  - Conservazione del tunnel RSD attivo nel passaggio Modalità Aereo → 4G/5G con keep-alive periodico e montaggio automatico del Developer Disk Image (DDI).
- **Simulazione GPS avanzata**:
  - **Punto Fisso**: tocca la mappa, cerca un indirizzo o inserisci coordinate decimali manuali.
  - **Percorso**: calcolo del tragitto pedonale/stradale con MapKit e movimento fluido a velocità selezionabile (**Camminata 5 km/h**, **Bici 18 km/h**, **Auto 50 km/h**).
  - **Ripristino GPS reale** immediato con un tocco.
- **Gestione Developer Disk Image (iOS 17+)**: pre-download e cache offline di `Image.dmg`, `Image.dmg.trustcache` e `BuildManifest.plist` con verifica di integrità.
- **Diagnostica e Log automatici sicuri**: in caso di errore salva un report completo (stato rete, interfacce, matrice TCP con `errno` POSIX, log Minimuxer e log nativi Rust `idevice`) con **redazione automatica delle chiavi private** (`private_key`, `RootPrivateKey`, `HostPrivateKey`, `EscrowBag`).

---

## Requisiti

| Requisito | Dettaglio |
| --- | --- |
| **Versione iOS** | iOS 17.0 o successivo (testato fino a iOS 27.2.1) |
| **Modalità Sviluppatore** | Attiva in `Impostazioni → Privacy e sicurezza → Modalità sviluppatore` |
| **Permesso Rete Locale** | Abilitato per LocSP in `Impostazioni → Privacy e sicurezza → Rete locale` |
| **Tunnel VPN Locale** | **Tunnel Integrato LocSP** (nessuna app esterna con account Developer/certificato) oppure **WireGuard** (App Store) + **EMProxy** (Apple ID gratuito su SideStore) |
| **Sideloading & Pairing** | **SideStore** + **iLoader** (o `idevice_pair`) per installazione e creazione del pairing file |

---

## 1. Installazione tramite iLoader e SideStore

### Passaggio A — Ottenere il file `.ipa` di LocSP

1. Apri la repository su GitHub e vai nella scheda **Actions**.
2. Seleziona l'ultima esecuzione completata del workflow **`Build LocSP IPA (Native Minimuxer + Built-In Tunnel + SideStore Pairing)`** (oppure avvialo manualmente con **Run workflow**).
3. Scarica l'artifact adatto al tuo metodo di firma:
   - **`LocSP-IPA` (`LocSP-unsigned.ipa`)**: versione completa con l'estensione **`LocSPTunnel.appex`** integrata. Consigliata se firmi con **Account Apple Developer a pagamento**, certificato Enterprise/di firma o **TrollStore** (permette di usare il **Tunnel Integrato LocSP** senza alcuna app VPN esterna).
   - **`LocSP-IPA-FreeAppleID` (`LocSP-FreeAppleID-unsigned.ipa`)**: versione senza estensione `LocSPTunnel.appex`. Consigliata se firmi con **Apple ID gratuito su SideStore** (Apple non consente l'entitlement `packet-tunnel-provider` agli account gratuiti). Si imposta automaticamente su **WireGuard + EMProxy** al primo avvio.
4. Trasferisci il file `.ipa` scelto sul tuo iPhone (tramite AirDrop, iCloud Drive o l'app **File**).

### Passaggio B — Preparare SideStore con iLoader (se non già installato)

Se non hai ancora **SideStore** sul tuo iPhone:

1. Scarica **iLoader** (o gli strumenti ufficiali di SideStore) sul tuo PC Windows, macOS o Linux.
2. Collega l'iPhone al computer tramite cavo USB, sblocca il dispositivo e tocca **Autorizza** sul popup di fiducia.
3. Avvia **iLoader** e segui la procedura guidata per:
   - Installare **SideStore** sul dispositivo con il tuo Apple ID.
   - Generare il **file di pairing** del dispositivo (formato RemotePairing / SideStore).
4. Su iPhone vai in `Impostazioni → Generali → VPN e gestione dispositivo`, seleziona il tuo profilo sviluppatore e tocca **Autorizza**.
5. Attiva la **Modalità Sviluppatore**:
   - Vai in `Impostazioni → Privacy e sicurezza → Modalità sviluppatore`.
   - Attiva l'interruttore, riavvia l'iPhone quando richiesto e conferma alla riaccensione.

### Passaggio C — Installare LocSP tramite SideStore

1. Attiva la tua VPN locale (**LocalDevVPN** o **WireGuard** con la configurazione di SideStore).
2. Apri **SideStore** sull'iPhone e vai nella scheda **My Apps**.
3. Tocca il pulsante **`+`** in alto a sinistra.
4. Seleziona il file **`LocSP-unsigned.ipa`** dall'app **File**.
5. Attendi il completamento della firma e dell'installazione (se richiesto, mantieni l'estensione/App ID proposta).
6. Apri **LocSP** e, al primo avvio, consenti l'accesso alla **Rete Locale** (e alla posizione se desideri centrare la mappa).

> **Suggerimento:** con un account Apple gratuito le app installate via SideStore scadono ogni 7 giorni. Ricorda di rinnovare LocSP periodicamente da **SideStore → My Apps → Refresh All**.

---

## 2. Configurazione del Tunnel Locale (Integrato o WireGuard + EMProxy)

Su iOS le app di terze parti non possono autenticarsi direttamente sui servizi di sistema tramite `127.0.0.1` (`remotepairingd` ignora l'handshake proveniente dal loopback diretto e `lockdownd` restituisce `EPERM`). Per questo motivo SideStore e LocSP utilizzano una **VPN di loopback locale** interamente on-device: il traffico internet **non viene mai inviato a server esterni** e il tuo indirizzo IP pubblico non cambia.

### Opzione 1 — Tunnel Integrato LocSP (nessuna app esterna, stile LocalDevVPN)

Disponibile nella build **`LocSP-unsigned.ipa`** firmata con account Apple Developer a pagamento, certificato di firma o TrollStore:

1. Apri **LocSP → Pairing & Tunnel (⚙️) → Tunnel VPN / Dati Mobili / Rete**.
2. Seleziona **Modalità Tunnel → `Tunnel Integrato LocSP`**.
3. Tocca **`Connetti`** (oppure il pulsante **`VPN`** direttamente nella schermata mappa) e accetta la creazione del profilo VPN personale di iOS.
4. LocSP avvia il proprio `NEPacketTunnelProvider` (`Device 10.7.0.0 → Peer 10.7.0.1`, personalizzabile in *Impostazioni IP Tunnel Integrato*) e si connette automaticamente.

### Opzione 2 — WireGuard + EMProxy integrato (consigliata con Apple ID gratuito su SideStore)

Funziona con entrambe le build ed è la modalità predefinita in **`LocSP-FreeAppleID-unsigned.ipa`** (non richiede LocalDevVPN):

1. Installa l'app gratuita **WireGuard** dall'App Store.
2. In **LocSP → Pairing & Tunnel (⚙️) → Tunnel VPN / Dati Mobili / Rete**, imposta **Modalità Tunnel** su **`WireGuard + EMProxy`**.
3. Verifica che **EMProxy Server (WireGuard)** risulti in ascolto su `127.0.0.1:51820` (peer automatico `10.7.0.1`).
4. Tocca **`Esporta Config WireGuard (LocSP_WireGuard.conf)`** e salvalo nell'app **File** oppure condividilo direttamente verso **WireGuard**.
5. Apri **WireGuard**, tocca **`+` → Crea da file o archivio**, importa `LocSP_WireGuard.conf` e attiva il tunnel.
6. Torna su **LocSP**: l'app riavvia automaticamente il socket UDP di EMProxy ed esegue l'handshake con WireGuard su `10.7.0.1` (puoi forzarlo in qualsiasi momento con **`Riavvia EMProxy e Handshake WireGuard`**).

### Opzione 3 — VPN Esterna (LocalDevVPN / StosVPN)

Se hai già **LocalDevVPN** o **StosVPN** installata sul dispositivo:

1. Seleziona **Modalità Tunnel → `VPN Esterna (LocalDevVPN / StosVPN)`** in LocSP.
2. Attiva il tunnel nell'app VPN esterna (`Tunnel IP 10.7.0.2/30` e `Device IP 10.7.0.1/32`), lasciando **`Override Peer IP`** vuoto in LocSP.

---

## 3. Processo di Pairing (Metodo SideStore)

LocSP utilizza esattamente gli stessi file di pairing di SideStore (`PairingFile_RemoteRP.plist` per RemotePairing e `PairingFile_Lockdown.plist` per Lockdown).

### Metodo A — Importazione del file di pairing (consigliato)

Puoi riutilizzare direttamente lo stesso file di pairing già generato per SideStore, oppure crearne uno nuovo:

1. **Generazione (una sola volta su PC/Mac)**:
   - Collega l'iPhone via USB al computer e autorizzalo.
   - Usa **iLoader** oppure **`idevice_pair`** per generare il file di pairing **RemotePairing** (`.plist` / `.rppairing`) o **Lockdown** (`.mobiledevicepairing`).
   - Trasferisci il file sull'iPhone (nell'app **File**).
2. **Importazione in LocSP**:
   - Apri **LocSP** e tocca l'icona **⚙️** (in alto a destra) o il pulsante **Configura / Pairing**.
   - Nella sezione **File di Pairing (Metodo SideStore)** tocca **`Importa File di Pairing SideStore`**.
   - Seleziona il file `.plist`, `.rppairing` o `.mobiledevicepairing` dall'app **File**.
3. LocSP riconosce automaticamente il formato:
   - Se il file contiene record RemotePairing e/o Lockdown, aggiorna gli indicatori verdi **`RemotePairing (RPPairing): Presente`** e/o **`Lockdown (.mobiledevicepairing): Presente`**.
   - Avvia subito la verifica di connessione con Minimuxer.

### Metodo B — Pairing Wireless senza PC

Permette di generare un file `RemotePairing` direttamente sul dispositivo tramite Bonjour (ove consentito dalla versione di iOS):

1. Assicurati che **Wi-Fi**, **Modalità Sviluppatore** e il permesso **Rete Locale** siano attivi.
2. In **LocSP → Pairing (⚙️) → Pairing Wireless Senza PC**, tocca **`Avvia Pairing Wireless (SideStore)`**.
3. LocSP avvia l'host Bonjour **`LocSP`** (`_remotepairing-pairable-host._tcp.`) e mantiene attivo un background task.
4. Avvia l'abbinamento wireless dalle impostazioni di sistema (o da un secondo dispositivo sulla stessa rete Wi-Fi) selezionando l'host **`LocSP`**.
5. Quando in LocSP compare il **PIN a 6 cifre**, inseriscilo per confermare l'abbinamento.
6. Al termine, LocSP salva automaticamente `PairingFile_RemoteRP.plist` e si riconnette.

> **Nota:** se i file di pairing sono già stati importati tramite il Metodo A, non è necessario ripetere il Pairing Wireless.

---

## 4. Utilizzo pratico: Wi-Fi e Dati Mobili (4G/5G)

### Utilizzo in Wi-Fi

1. Attiva **LocalDevVPN** (o WireGuard + EMProxy).
2. Apri **LocSP** e attendi che il pallino di stato diventi **verde** (`SideStore RemotePairing OK`).
3. Alla prima simulazione il **Developer Disk Image (DDI)** viene scaricato e montato automaticamente (oppure puoi montarlo prima dalla sezione impostazioni).
4. Scegli una posizione sulla mappa e tocca **`Simula Posizione`** (oppure imposta un **`Percorso`** e tocca **`Avvia Percorso`**).

### Utilizzo su soli Dati Mobili (4G/5G senza Wi-Fi)

Su iOS recente, quando il Wi-Fi è spento e i Dati Mobili sono attivi, il daemon `remotepairingd` non accetta *nuove* connessioni TCP sul tunnel VPN, ma mantiene aperta una sessione RSD **già stabilita**. LocSP gestisce questo comportamento automaticamente con la seguente procedura:

1. **Pre-scarica il DDI una sola volta** (con internet attivo, Wi-Fi o 4G/5G):
   - Vai in **LocSP → Pairing (⚙️) → Developer Disk Image (iOS 17+)**.
   - Tocca **`Scarica DDI Offline (Wi-Fi / 4G-5G)`** e attendi che compaia **`Cache DDI offline pronta (~20 MB)`**.
2. **Aggancia il tunnel RSD**:
   - Assicurati che **LocalDevVPN** sia **ON** e il **Wi-Fi** sia **OFF**.
   - Apri **LocSP**, quindi dal Centro di Controllo attiva la **Modalità Aereo** per ~3 secondi restando su LocSP.
   - LocSP rileva il cambio rete, aggancia il tunnel su `10.7.0.2` e lo stato diventa **verde** (`Tunnel agganciato (...)`).
3. **Torna su 4G/5G e monta il DDI automaticamente**:
   - **Senza chiudere LocSP**, disattiva la **Modalità Aereo**.
   - LocSP preserva il tunnel RSD vivo con un keep-alive leggero ogni 20 secondi, riprende la connessione 4G/5G e **monta automaticamente il Developer Disk Image** (usando i file in cache locale + la firma Apple TSS su rete mobile).
4. Ora puoi usare liberamente **Simula Posizione**, **Percorso** e **Stop** su **4G/5G**.

---

## 5. Guida a tutte le impostazioni e schermate

### Schermata Principale (Mappa)

| Elemento | Funzione |
| --- | --- |
| **Barra di ricerca** | Cerca indirizzi, città o luoghi di interesse tramite MapKit. |
| **Pulsante ⚙️ / 🔗** | Apre la schermata *Pairing SideStore*. Il colore indica lo stato: **Verde** (pronto), **Blu** (verifica), **Arancione** (pairing mancante), **Rosso** (VPN/tunnel non pronto). |
| **Riepilogo connessione** | Mostra protocollo attivo, trasporto di rete (`Wi-Fi + VPN`, `Dati Mobili + VPN`, `VPN Locale`), `peer:porta` e stato del DDI (`DDI attivo` / `DDI auto`). |
| **Modalità (`Punto Fisso` / `Percorso`)** | In *Punto Fisso* un tocco sulla mappa sposta il pin (e aggiorna live il GPS se la simulazione è attiva). In *Percorso* un tocco imposta la destinazione e calcola il tragitto. |
| **Velocità** *(solo in Percorso)* | Seleziona **Camminata (5 km/h)**, **Bici (18 km/h)** o **Auto (50 km/h)** con barra di avanzamento e distanza residua. |
| **Pulsante mirino (coordinate manuali)** | Permette di inserire manualmente latitudine e longitudine in gradi decimali (supporta sia `.` sia `,`). |
| **Simula Posizione / Avvia Percorso** | Avvia la simulazione GPS (montando il DDI se necessario). |
| **Stop / Ripristina GPS reale (↩)** | Interrompe la simulazione e ripristina la posizione reale del dispositivo (`location_simulation_clear`). |
| **Vedi Log Errore / Condividi Log** | Compare automaticamente in caso di errore per consultare o condividere subito il report diagnostico. |

### Schermata Impostazioni (`Pairing SideStore`)

#### 1. Stato Connessione
- Mostra lo stato dettagliato di Minimuxer (`Connesso (RemotePairing • 10.7.0.2:60063)`), lo stato del DDI e la rete attiva (`Wi-Fi + VPN`, `Dati Mobili + VPN`, ecc.).
- **Pulsante ↻**: forza un nuovo controllo di connessione e stato DDI.
- **Guida rapida 4G/5G**: compare automaticamente quando sei su soli Dati Mobili e non ancora connesso.

#### 2. File di Pairing (Metodo SideStore)
- **Stato RemotePairing / Lockdown**: mostra quali file di pairing sono presenti nei documenti dell'app.
- **Importa File di Pairing SideStore**: apre il selettore File di iOS per importare `.plist`, `.rppairing` o `.mobiledevicepairing`.
- **Protocollo Attivo**:
  - `Automatico (SideStore)` *(consigliato)*: usa RemotePairing con scoperta porta Bonjour e tenta Lockdown (`62078`) come fallback automatico se presente.
  - `RemotePairing (RPPairing)`: forza il protocollo RemotePairing moderno (iOS 17+).
  - `Lockdown (.mobiledevicepairing)`: forza il protocollo Lockdown classico (`62078`).
- **Rimuovi File di Pairing**: elimina tutti i file di pairing salvati (con conferma).

#### 3. Pairing Wireless Senza PC
- **Avvia / Annulla Pairing Wireless (SideStore)**: pubblica l'host Bonjour `_remotepairing-pairable-host._tcp.` e mostra il PIN a 6 cifre quando un dispositivo si collega.

#### 4. Tunnel VPN / Dati Mobili / Rete
- **Modalità Tunnel**:
  - `Tunnel Integrato LocSP`: gestisce la connessione VPN integrata (`LocSPTunnel.appex`), con controlli **Connetti / Disconnetti**, configurazione IP avanzata (`Device IP`, `Peer IP`, `Subnet Mask`) e ripristino del profilo VPN di sistema.
  - `WireGuard + EMProxy`: avvia il server locale `EMProxy` (`127.0.0.1:51820`), forza il peer `10.7.0.1`, offre il pulsante **`Riavvia EMProxy e Handshake WireGuard`** e la condivisione di **`LocSP_WireGuard.conf`**.
  - `VPN Esterna (LocalDevVPN / StosVPN)`: utilizza una VPN locale esterna, con **Override Peer IP** opzionale (vuoto = auto).
  - `Server Remoto`: connette LocSP a un indirizzo IP remoto specificato manualmente.
- **Porta RemotePairing**: opzionale; lasciala **vuota** per la ricerca automatica via Bonjour (con fallback su `49152`).
- **Salva e Verifica Connessione**: salva le preferenze di rete e testa subito il tunnel.
- **Cerca Porta Bonjour (`_remotepairing._tcp`)**: scansiona la rete locale e mostra i servizi `_remotepairing._tcp.` rilevati con hostname, indirizzi IP risolti e porta attiva; toccando una voce la porta viene applicata e salvata subito.

#### 5. Developer Disk Image (iOS 17+)
- **Cache DDI offline**: indica se i 3 file (`Image.dmg`, `Image.dmg.trustcache`, `BuildManifest.plist`) sono già scaricati e validati in `Documents/DMG/`.
- **Scarica DDI Offline (Wi-Fi / 4G-5G)**: scarica o verifica la cache offline senza richiedere che il tunnel VPN sia già connesso.
- **Stato montaggio + Monta Developer Disk Image ora**: verifica se il DDI è già montato su iOS e, in caso contrario, esegue la personalizzazione Apple TSS e il montaggio via `image_mounter`.

#### 6. Log Errori e Diagnostica
- **Apri / Condividi Ultimo Log Errore**: apre o esporta `locsp_last_error.log` (accessibile anche da **File → Su iPhone → LocSP**).
- **Crea e Apri Snapshot Diagnostico**: genera uno snapshot completo on-demand comprensivo della **TCP Probe Matrix** con gli `errno` POSIX esatti su ogni interfaccia e porta.
- **Elenco log recenti (`Logs/`)**: mostra fino agli ultimi 8 file di log salvati, consultabili con copia negli appunti e condivisione.
- **Cancella Log Salvati**: elimina i file di log salvati e azzera il buffer in memoria.

---

## 6. Risoluzione dei problemi (Troubleshooting)

| Problema | Causa probabile | Soluzione |
| --- | --- | --- |
| **Tunnel VPN non raggiungibile / `ECONNREFUSED`** | Su iOS `remotepairingd` ha cambiato porta rispetto a `49152` oppure sei su 4G/5G senza aver agganciato il tunnel. | 1) Tocca **`Cerca Porta Bonjour`** e seleziona la porta rilevata (o riavvia l'iPhone per riportare il daemon su `49152`).<br>2) Su **4G/5G**, esegui il passaggio **Modalità Aereo 3s → LocSP verde → disattiva Modalità Aereo**.<br>3) Lascia `Override Peer IP` vuoto. |
| **Il DDI si scarica ma non si monta** | In Modalità Aereo manca internet per la firma Apple TSS (`gs.apple.com`), oppure Modalità Sviluppatore è disattiva. | Assicurati che il DDI sia in cache offline, aggancia il tunnel in Modalità Aereo e **disattiva Modalità Aereo senza chiudere LocSP**: il montaggio partirà automaticamente su 4G/5G. |
| **Errore file di pairing non accettato** | Il file di pairing è obsoleto, appartiene a un altro dispositivo o è stato invalidato da un aggiornamento iOS. | Rigenera un nuovo file **RemotePairing** via `iLoader` o `idevice_pair` collegando l'iPhone via USB e reimportalo in LocSP. |
| **La mappa non ripristina la posizione reale** | L'app è stata chiusa durante la simulazione senza premere Stop. | Riapri LocSP, riconnetti il tunnel e premi **Stop / Ripristina GPS reale (↩)** (in alternativa un riavvio dell'iPhone azzera sempre la simulazione di sistema). |
| **Dove trovo i log per il debug?** | I log vengono salvati automaticamente nella cartella Documenti condivisa dell'app. | Apri l'app **File → Su iPhone → LocSP → `locsp_last_error.log`** (oppure la sottocartella `Logs/`). Tutte le chiavi private sono redatte automaticamente (`<REDACTED>`). |

---

## 7. Architettura e Build da sorgente

### Struttura del progetto

```text
LocSP/
├── LocSP/
│   ├── LocSPApp.swift               # Entry point SwiftUI
│   ├── ContentView.swift            # Mappa MapKit, toggle rapido VPN integrata, controlli Punto Fisso / Percorso
│   ├── LocationManager.swift        # Gestione Minimuxer, pairing, 4 modalità tunnel, keep-alive RSD, DDI, EMProxy
│   ├── BuiltInVPNManager.swift      # Controller NETunnelProviderManager con discovery dinamico dell'AppEx
│   ├── PairingSettingsView.swift    # UI impostazioni tunnel, pairing, Bonjour, DDI e log viewer
│   ├── BonjourPortDiscovery.swift   # Risolutore Bonjour (_remotepairing._tcp.) con estrazione porta e IP
│   ├── LocSPLogger.swift            # Logger persistente, snapshot diagnostici, TCP matrix e redazione segreti
│   ├── LocSP.entitlements           # Entitlements allow-vpn e packet-tunnel-provider (build Full)
│   └── Info.plist                   # Dichiarazioni Bonjour, Rete Locale, UIFileSharingEnabled
├── LocSPTunnel/
│   ├── PacketTunnelProvider.swift   # NEPacketTunnelProvider loopback IPv4 integrato (equivalente LocalDevVPN)
│   ├── LocSPTunnel.entitlements     # Entitlement packet-tunnel-provider per l'estensione
│   └── Info.plist                   # Configurazione estensione com.apple.networkextension.packet-tunnel
├── Dependencies/
│   └── Minimuxer/                   # Stack SideStore Minimuxer + DeviceGateway + EMProxy + IDevice FFI
├── project.yml                      # Specifica XcodeGen (app LocSP + app-extension LocSPTunnel)
└── .github/workflows/build.yml      # CI macOS: build Rust idevice + XcodeGen + 2 IPA (Full e Free Apple ID)
```

### Compilazione automatica via GitHub Actions

Il workflow [`.github/workflows/build.yml`](.github/workflows/build.yml) esegue automaticamente su macOS:
1. Compilazione di `SideStore/idevice` (`v0.1.68-ss-3e55c84`) per `aarch64-apple-ios` con le feature `obfuscate` e `location_simulation` (con caching di `IDevice.xcframework` e verifica dei simboli FFI).
2. Generazione del progetto Xcode con `xcodegen generate` a partire da [`project.yml`](project.yml) (app principale `LocSP` + estensione `LocSPTunnel`).
3. Risoluzione dei pacchetti Swift, archiviazione `Release` unsigned (`generic/platform=iOS`) e verifica della presenza di `LocSP.app/PlugIns/LocSPTunnel.appex`.
4. Creazione dei due artifact: **`LocSP-IPA`** (`LocSP-unsigned.ipa` con tunnel integrato e firma ad-hoc con entitlements) e **`LocSP-IPA-FreeAppleID`** (`LocSP-FreeAppleID-unsigned.ipa` senza AppEx per Apple ID gratuito su SideStore).

---

## Crediti & Disclaimer

- Stack di pairing e comunicazione basato su **SideStore / Minimuxer** e **`jkcoxson/idevice`** (fork `SideStore/idevice`).
- Developer Disk Images personalizzati forniti dal repository `doronz88/DeveloperDiskImage`.
- **Uso previsto**: LocSP è progettato esclusivamente per scopi di sviluppo, debug e test QA di applicazioni basate sulla geolocalizzazione su dispositivi di propria proprietà.
