# Whoop maison : NOOP + réveil intelligent + 15 indicateurs

Fork personnel de [NOOP](https://github.com/ryanbr/noop) pour une WHOOP 4.0 sur iPhone. NOOP fait déjà
l'essentiel (récupération, effort, sommeil, VFC, alerte maladie, journal, caféine). Ce fork ajoute ce qui
manquait, avec les composants de design de NOOP pour que tout ait le même look que le reste de l'app.

Pour installer l'app : branche **`installation`**, fichier [INSTALLATION.md](INSTALLATION.md).

## 1. Réveil intelligent (Plus → Alarmes)

Une fenêtre de 15 à 45 min avant l'alarme du bracelet. Dès que la fréquence cardiaque remonte d'au moins
6 bpm au-dessus de son plus bas de la fenêtre, signe d'un sommeil plus léger, le bracelet vibre (jusqu'à
3 fois) et une notification s'affiche. Sinon, l'alarme du bracelet sonne à l'heure prévue. Même détecteur
que la version Android de NOOP. Il faut la capture continue de la VFC (Paramètres → Avancé → VFC).

## 2. Mes indicateurs (Plus → Mes indicateurs)

Quinze mesures calculées sur le téléphone avec les données que NOOP enregistre déjà. Chaque tuile a un
bouton ⓘ qui explique la mesure.

| Section | Indicateur | Ce que c'est |
|---|---|---|
| Nuit | Plancher cardiaque | Moment de la nuit où la FC atteint sa demi-heure la plus basse, en part de la nuit |
| Nuit | Vitesse de descente | Constante de temps de la descente de la FC après l'endormissement |
| Nuit | Temps d'endormissement | Du coucher à la première phase de sommeil |
| Nuit | Délai avant le paradoxal | De l'endormissement au premier sommeil paradoxal |
| Rythme | Hausse au réveil | Pic de FC dans les 15 min après le réveil, moins les 10 dernières min de sommeil |
| Rythme | Jet lag social | Écart du milieu de sommeil entre nuits libres et nuits de cours |
| Rythme | Régularité du sommeil | Sleep Regularity Index sur 14 jours, de −100 à 100 |
| Rythme | Coût du week-end | Charge lundi-mardi moins mercredi-vendredi, 8 semaines |
| Aujourd'hui | Vigilance | Modèle à trois processus (Åkerstedt et Folkard) : meilleur créneau de 2 h |
| Aujourd'hui | Sensibilité à la caféine | Hausse de FC 30 à 90 min après un café noté |
| Aujourd'hui | Sommeil et résultats | Corrélation entre une note du journal (concentration, note de contrôle) et la nuit d'avant |
| Entraînement | Stabilité de la VFC | Coefficient de variation du ln de la VFC sur 7 nuits |
| Entraînement | Polarisation | Minutes d'effort faciles / au seuil / dures sur 14 jours |
| Entraînement | Heure limite du sport | Heure de fin après laquelle la FC de repos de la nuit monte de 2 bpm |
| Habitudes | Habitudes et endormissement | Effet de chaque question oui/non du journal sur l'endormissement |

Toutes les formules sont dans `Packages/StrandAnalytics/Sources/StrandAnalytics/MyIndicators.swift`,
testées dans `MyIndicatorsTests.swift` (valeurs attendues vérifiées avec un jumeau Python).

## Fichiers ajoutés ou modifiés

| Fichier | Rôle |
|---|---|
| `Packages/StrandAnalytics/Sources/StrandAnalytics/SleepWindowWatcher.swift` | Détecteur du réveil intelligent, jumeau de la version Android |
| `Packages/StrandAnalytics/Sources/StrandAnalytics/MyIndicators.swift` | Les 15 indicateurs, purs et testables |
| `Packages/StrandAnalytics/Tests/StrandAnalyticsTests/SleepWindowWatcherTests.swift`, `MyIndicatorsTests.swift` | Les tests |
| `StrandiOS/App/SmartWakeController.swift`, `SmartWakeCard.swift` | Réveil intelligent : logique et carte de l'écran Alarmes |
| `StrandiOS/App/MyIndicatorsView.swift` | Écran « Mes indicateurs » |
| `StrandiOS/App/RootTabView.swift`, `StrandiOSApp.swift`, `Strand/Screens/SmartAlarmView.swift` | Branchements |
| `Strand/Resources/Localizable.xcstrings` | Textes en anglais et en français |
| `.github/workflows/whoop-maison-ios.yml` | Teste et compile l'app iPhone à chaque push sur `main` ou `installation` |

## Limites honnêtes

- Rien n'a encore tourné sur un vrai bracelet. La première compilation se fait sur GitHub.
- Les phases de sommeil sont estimées par NOOP : les indicateurs qui en dépendent sont approximatifs.
- Ce sont des mesures personnelles, comparées à ton propre historique. Pas un dispositif médical.

## Licence

Comme NOOP : [PolyForm Noncommercial 1.0.0](LICENSE). Usage personnel et non commercial uniquement.
Required Notice: Copyright 2026 NoopApp. Non affilié à WHOOP.
