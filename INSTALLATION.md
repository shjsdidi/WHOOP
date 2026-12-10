# Installer Whoop maison sur ton iPhone

Il faut ton PC **une seule fois** (étape 1). Tout le reste se fait depuis le téléphone.

## 1. Installer SideStore (une fois, avec le PC)

SideStore installe des apps hors App Store avec ton identifiant Apple gratuit, et les renouvelle tout seul
tous les 7 jours. Suis le guide officiel : [docs.sidestore.io](https://docs.sidestore.io). Compte environ
20 minutes. À la fin, l'app SideStore est sur ton iPhone.

## 2. Fabriquer l'app (depuis le téléphone, sur github.com)

1. Ouvre ton fork sur github.com, onglet **Actions**.
2. La première fois, appuie sur **I understand my workflows, go ahead and enable them**.
3. Choisis **Whoop maison (iPhone)** → **Run workflow** → branche **installation** → **Run workflow**.
4. Attends que la pastille passe au vert (20 à 30 minutes). Si elle passe au rouge, ouvre le run et
   envoie la fin du journal d'erreurs : c'est la première compilation, une correction peut être nécessaire.

Le workflow se relance tout seul à chaque mise à jour des branches `main` ou `installation`.

## 3. Installer l'app

1. Sur ton fork, ouvre **Releases** → **whoop-maison-latest** et télécharge `NOOP-whoop-maison.ipa`.
2. Ouvre **SideStore** → **My Apps** → **+** → choisis le fichier téléchargé.
3. L'app NOOP apparaît sur ton écran d'accueil.

## 4. Premier lancement

1. **Ferme l'app WHOOP officielle** (et désinstalle-la si possible) : le bracelet n'accepte qu'une app à la fois.
2. Ouvre NOOP et appaire ta WHOOP 4.0.
3. **Paramètres → Avancé → VFC** : active **Capture continue de la VFC** (garde « Nuit uniquement »).
4. **Plus → Alarmes** : active l'alarme du bracelet, puis le **réveil intelligent**, et choisis ta fenêtre.
5. **Plus → Mes indicateurs** : les mesures se remplissent au fil des nuits (il en faut au moins 7 pour
   la plupart).

## Mettre à jour

Quand le code change, le workflow refait l'app. Télécharge la nouvelle `NOOP-whoop-maison.ipa` et
réinstalle-la par-dessus avec SideStore : tes données restent.

## En cas de problème

- **L'app ne s'installe pas** : vérifie que SideStore est à jour et que tu as moins de 3 apps installées
  avec lui (limite d'Apple pour un identifiant gratuit).
- **Le bracelet ne s'appaire pas** : l'app WHOOP officielle est sans doute encore ouverte. Ferme-la de force.
- **Le réveil intelligent ne fait rien** : regarde le résultat de la nuit sur sa carte (Plus → Alarmes).
  « Aucune fréquence cardiaque reçue » veut dire que la capture continue de la VFC était coupée.
