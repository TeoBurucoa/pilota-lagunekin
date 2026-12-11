# Pilota Lagunekin

Planning partagé et personnalisable pour répartir équitablement quatre joueurs
lors d'un rendez-vous hebdomadaire.

## Lancer le site

```bash
npm install
npx vite
```

Sans configuration, l'application démarre en mode démo avec dix joueurs
fictifs. Les modifications ne sont alors pas partagées.

## Activer le partage

1. Créer un projet gratuit sur [Supabase](https://supabase.com).
2. Ouvrir l'éditeur SQL et exécuter, dans cet ordre :
   - `supabase/schema.sql`
   - `supabase/multi-groups.sql`
   - `supabase/admin-space.sql`
   - `supabase/add-player-locks.sql`
   - `supabase/add-group-features.sql`
   - `supabase/add-sport.sql`
   - `supabase/add-manual-sessions.sql`
   - `supabase/admin-only-group-settings.sql`
   - `supabase/add-session-guests.sql`
   - `supabase/admin-login.sql`
   - `supabase/add-football-and-on-demand.sql`
   - `supabase/add-group-events.sql`
   - `supabase/add-payments.sql`
   - `supabase/add-history.sql`
   - `supabase/add-event-guests.sql`
   - `supabase/add-group-admins.sql`
3. Copier `.env.example` vers `.env`.
4. Dans les réglages API du projet Supabase, copier l'URL et la clé anonyme
   dans `.env`.
5. Relancer le serveur.

La page d'accueil permet de créer plusieurs groupes indépendants. Chaque groupe
choisit son sport (pelote, padel ou football), son nom, son jour, son heure, sa
fréquence et son message principal. Il peut aussi utiliser uniquement des
créneaux à la demande. Les groupes de padel et de football ont chacun leur thème.
Les fréquences proposées sont hebdomadaire, toutes les deux semaines et toutes
les quatre semaines. Un lien privé contenant une clé secrète est ensuite créé :
il faut conserver et partager ce lien complet avec les membres concernés.

Le bouton « Recalculer le planning » prépare les douze prochaines semaines. À
chaque semaine, l'algorithme choisit les quatre joueurs ayant le moins de
parties, puis ceux qui n'ont pas joué depuis le plus longtemps. Les anciennes
parties sont conservées ; seules les dates à venir sont recalculées. Un cadenas
permet de fixer un joueur sur un créneau : il y reste lors des recalculs.

Pour chaque jeudi, un joueur non retenu peut se déclarer « disponible en
renfort ». Si l'un des quatre joueurs est retiré, une place libre apparaît et
un remplaçant disponible peut être ajouté en un clic.

### Mettre à jour une base déjà créée

Si l'ancienne version est déjà installée, exécuter d'abord
`supabase/add-availability.sql` si nécessaire, puis
`supabase/multi-groups.sql`, puis `supabase/admin-space.sql`,
`supabase/add-player-locks.sql`, `supabase/add-group-features.sql`,
`supabase/add-sport.sql`, `supabase/add-manual-sessions.sql`,
`supabase/admin-only-group-settings.sql`, `supabase/add-session-guests.sql`,
`supabase/admin-login.sql`, `supabase/add-football-and-on-demand.sql` et
`supabase/add-group-events.sql`, puis `supabase/add-payments.sql`. Les anciennes
données sont conservées dans un premier groupe. Exécuter enfin
`supabase/add-history.sql`, puis `supabase/add-event-guests.sql`, puis
`supabase/add-group-admins.sql`. La dernière requête de `multi-groups.sql` affiche
le chemin privé du premier groupe.

## Mise en ligne

Le projet peut être déployé sur Vercel ou Netlify. Il faut y déclarer les deux
variables `VITE_SUPABASE_URL` et `VITE_SUPABASE_ANON_KEY`.

Chaque groupe est isolé par les règles de sécurité Supabase. Toute personne
possédant le lien privé d'un groupe peut toutefois gérer ses joueurs et son
planning : ce lien doit donc être traité comme un mot de passe.

## Administration

Le script `supabase/admin-space.sql` affiche, dans son résultat, un chemin de
la forme `/?admin=...`. Ajoutez ce chemin à l'adresse du site et conservez le
lien obtenu : il ouvre la liste de tous les groupes et permet d'accéder à
chacun d'eux. Ce lien donne accès à toute l'application et doit être conservé
comme un mot de passe administrateur.

Les identifiants de ce compte (le « super-administrateur ») se définissent à la
fin de `supabase/admin-login.sql`.

Depuis cet espace, le super-administrateur peut aussi nommer un
« administrateur de groupe » pour chaque groupe : un identifiant et un mot de
passe (bouton « Nommer un administrateur »). Ce compte se connecte sur la même
page d'administration mais ne voit et ne gère que son groupe : réglages,
planning, joueurs, événements, paiements et suppression de parties passées. Il
ne peut ni supprimer le groupe ni voir les autres groupes.

Dans la page d'un groupe, un administrateur peut annuler un créneau régulier à
venir (par exemple si le fronton est indisponible) : le créneau disparaît du
planning et les recalculs ne le remettent pas. Il peut le rétablir depuis la
liste « Créneaux annulés » affichée sous le planning.
