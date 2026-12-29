# LocSP

**LocSP** è un'app per iPhone che ti permette di **simulare la posizione GPS** direttamente dal telefono, senza usare il computer dopo la configurazione iniziale. Funziona sia in **Wi-Fi** sia su **Dati Mobili (4G/5G)** ed è compatibile al 100% con un **Apple ID gratuito**.

---

## Cosa fa

- **Punto fisso**: tocca un punto sulla mappa, cerca un indirizzo o inserisci le coordinate per spostare subito il GPS.
- **Percorso simulato**: scegli una destinazione e muoviti lungo la strada a piedi (**5 km/h**), in bici (**18 km/h**) o in auto (**50 km/h**).
- **Ripristino immediato**: premi **Stop** (o la freccia indietro) per tornare alla posizione reale.
- **Interfaccia Liquid Glass**: design nativo in stile iOS con supporto a Modalità Chiara e Scura.
- **Log automatici**: in caso di errore salva un file di diagnostica pronto da condividere (senza mai includere dati o chiavi private).

---

## Cosa ti serve prima di iniziare

1. Un iPhone con **iOS 17 o successivo**.
2. **SideStore** già installato (puoi installarlo facilmente dal PC con **iLoader**) e il suo **file di pairing** (`.plist`, `.rppairing` o `.mobiledevicepairing`).
3. L'app gratuita **Clash Mi** scaricata dall'App Store.
4. La **Modalità Sviluppatore** attiva su iPhone (`Impostazioni → Privacy e sicurezza → Modalità sviluppatore`).

---

## Guida passo-passo (5 minuti)

### 1. Scarica e installa LocSP

1. Su questa pagina GitHub apri la scheda **Actions**, entra nell'ultima build verde e scarica l'artifact **`LocSP-IPA`**.
2. Estrai lo ZIP per ottenere **`LocSP-unsigned.ipa`** e salvalo nell'app **File** dell'iPhone.
3. Apri **SideStore → My Apps**, tocca **`+`** in alto a sinistra e seleziona **`LocSP-unsigned.ipa`**.
4. Apri **LocSP** e accetta il permesso **Rete Locale** quando iOS lo chiede.

> **Nota:** con un Apple ID gratuito ricorda di premere **Refresh All** su SideStore almeno una volta ogni 7 giorni.

### 2. Configura Clash Mi (una sola volta)

Per comunicare con il GPS di iOS serve un piccolo "ponte" locale sul telefono. Non invia traffico a server esterni e **non cambia il tuo IP**.

1. Scarica **Clash Mi** gratis dall'App Store.
2. Apri **LocSP**, tocca il pulsante impostazioni (**icona cursori** in alto a destra) e vai in **Tunnel Loopback → Clash Mi Loopback**.
3. Tocca **`Esporta LocSP_ClashMi_loopback.yaml`** e salvalo su **File** (o condividilo direttamente con Clash Mi).
4. Apri **Clash Mi**, importa `LocSP_ClashMi_loopback.yaml` nei profili e **attiva il tunnel**.

### 3. Importa il file di pairing

1. Torna su **LocSP → Impostazioni → Pairing SideStore**.
2. Tocca **`Importa File di Pairing`** e seleziona lo stesso file di pairing che usi già per **SideStore**.
3. Attendi qualche secondo: appena il pallino in alto diventa **verde**, sei pronto!

---

## Come usare LocSP

### In Wi-Fi (più veloce)
1. Assicurati che il tunnel in **Clash Mi** sia acceso.
2. Apri **LocSP** e verifica che lo stato sia **verde**.
3. Tocca un punto sulla mappa (o cercalo in alto) e premi **`Simula Posizione`**.
   - Alla prima volta LocSP scarica e monta automaticamente il file di sistema (*Developer Disk Image*, ~20 MB).

### Su Dati Mobili (4G/5G senza Wi-Fi)
1. **Solo la prima volta** (con internet acceso): vai in **Impostazioni → Developer Disk Image** e tocca **`Scarica DDI`**.
2. Con **Clash Mi attivo** e **Wi-Fi spento**, apri **LocSP** e attiva la **Modalità Aereo** per **3–5 secondi** restando dentro LocSP finché il pallino diventa **verde**.
3. **Senza chiudere LocSP**, disattiva la **Modalità Aereo**: la connessione rimane attiva su 4G/5G e puoi simulare la posizione normalmente.

---

## Problemi comuni

| Problema | Soluzione rapida |
| --- | --- |
| **Stato rosso / "Tunnel non pronto"** | Controlla che **Clash Mi** sia attivo con `LocSP_ClashMi_loopback.yaml`. Se sei in 4G/5G, fai il passaggio di 3–5 s in Modalità Aereo. Se non basta, in Impostazioni tocca **`Cerca Porta Bonjour`**. |
| **"Pairing mancante" o non accettato** | Reimporta il file di pairing di SideStore (se hai aggiornato iOS potrebbe servire rigenerarlo da PC con **iLoader**). |
| **La posizione reale non torna** | Riapri LocSP e premi **Stop** (oppure riavvia l'iPhone: il GPS torna sempre reale). |
| **Vuoi segnalare un errore?** | Apri **Impostazioni → Diagnostica e Log → Condividi**, oppure prendi il file in `File → Su iPhone → LocSP → locsp_last_error.log`. |

---

## Crediti e note

- Basato sullo stack open-source **SideStore / Minimuxer** e **`SideStore/idevice`**, con profilo loopback ispirato a **StikDebug**.
- Pensato esclusivamente per scopi di test e sviluppo su dispositivi di propria proprietà.
