-- À exécuter une seule fois après add-event-guests.sql.
-- Deux niveaux d'administration :
--   - le super-administrateur (les identifiants existants) garde tous les
--     pouvoirs sur tous les groupes : ses lignes ont group_id null ;
--   - un administrateur peut être nommé pour un seul groupe : il n'a de
--     pouvoirs que sur ce groupe.
-- Un administrateur (super ou de groupe) peut aussi annuler un créneau
-- récurrent : il disparaît du planning et les recalculs ne le recréent pas.

alter table public.app_admins
  add column if not exists group_id uuid
    references public.groups(id) on delete cascade;

alter table public.sessions
  add column if not exists cancelled boolean not null default false;

create or replace function public.request_is_super_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from app_admins
    where group_id is null
      and token::text = (
        coalesce(current_setting('request.headers', true), '{}')::jsonb
          ->> 'x-admin-token'
      )
  );
$$;

revoke all on function public.request_is_super_admin() from public;
grant execute on function public.request_is_super_admin()
  to anon, authenticated;

create or replace function public.request_admin_group_id()
returns uuid
language sql
stable
security definer
set search_path = public
as $$
  select group_id
  from app_admins
  where group_id is not null
    and token::text = (
      coalesce(current_setting('request.headers', true), '{}')::jsonb
        ->> 'x-admin-token'
    )
  limit 1;
$$;

revoke all on function public.request_admin_group_id() from public;
grant execute on function public.request_admin_group_id()
  to anon, authenticated;

-- Vrai si l'appelant peut administrer le groupe désigné par le lien utilisé :
-- le super-administrateur, ou l'administrateur de ce groupe précis.
create or replace function public.request_can_manage_group()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select request_is_super_admin()
    or (
      request_admin_group_id() is not null
      and request_admin_group_id() = request_group_id()
    );
$$;

revoke all on function public.request_can_manage_group() from public;
grant execute on function public.request_can_manage_group()
  to anon, authenticated;

-- Un administrateur de groupe ne voit que son groupe dans l'espace
-- d'administration ; le super-administrateur voit tout.
drop policy if exists "Token or admin can read groups" on public.groups;
create policy "Token or admin can read groups"
  on public.groups for select to anon, authenticated
  using (
    id = request_group_id()
    or request_is_super_admin()
    or id = request_admin_group_id()
  );

drop policy if exists "Admin can update its group" on public.groups;
create policy "Admin can update its group"
  on public.groups for update to anon, authenticated
  using (id = request_group_id() and request_can_manage_group())
  with check (
    id = request_group_id()
    and request_can_manage_group()
    and access_token::text = (
      coalesce(current_setting('request.headers', true), '{}')::jsonb
        ->> 'x-group-token'
    )
  );

-- Seul le super-administrateur peut supprimer un groupe entier.
drop policy if exists "Admin can delete groups" on public.groups;
create policy "Super admin can delete groups"
  on public.groups for delete to anon, authenticated
  using (request_is_super_admin());

drop policy if exists "Admin can add group events" on public.group_events;
create policy "Admin can add group events"
  on public.group_events for insert to anon, authenticated
  with check (
    group_id = request_group_id() and request_can_manage_group()
  );

drop policy if exists "Admin can update group events" on public.group_events;
create policy "Admin can update group events"
  on public.group_events for update to anon, authenticated
  using (group_id = request_group_id() and request_can_manage_group())
  with check (group_id = request_group_id() and request_can_manage_group());

drop policy if exists "Admin can remove group events" on public.group_events;
create policy "Admin can remove group events"
  on public.group_events for delete to anon, authenticated
  using (group_id = request_group_id() and request_can_manage_group());

drop policy if exists "Admin can add event guests" on public.event_guests;
create policy "Admin can add event guests"
  on public.event_guests for insert to anon, authenticated
  with check (
    request_can_manage_group()
    and exists (
      select 1
      from public.group_events
      where group_events.id = event_guests.event_id
        and group_events.group_id = request_group_id()
    )
  );

drop policy if exists "Admin can remove event guests" on public.event_guests;
create policy "Admin can remove event guests"
  on public.event_guests for delete to anon, authenticated
  using (
    request_can_manage_group()
    and exists (
      select 1
      from public.group_events
      where group_events.id = event_guests.event_id
        and group_events.group_id = request_group_id()
    )
  );

drop policy if exists "Admin can add month costs" on public.month_costs;
create policy "Admin can add month costs"
  on public.month_costs for insert to anon, authenticated
  with check (
    group_id = request_group_id()
    and request_can_manage_group()
    and (
      paid_by is null
      or exists (
        select 1
        from public.players
        where players.id = month_costs.paid_by
          and players.group_id = request_group_id()
      )
    )
  );

drop policy if exists "Admin can update month costs" on public.month_costs;
create policy "Admin can update month costs"
  on public.month_costs for update to anon, authenticated
  using (group_id = request_group_id() and request_can_manage_group())
  with check (
    group_id = request_group_id()
    and request_can_manage_group()
    and (
      paid_by is null
      or exists (
        select 1
        from public.players
        where players.id = month_costs.paid_by
          and players.group_id = request_group_id()
      )
    )
  );

drop policy if exists "Admin can remove month costs" on public.month_costs;
create policy "Admin can remove month costs"
  on public.month_costs for delete to anon, authenticated
  using (group_id = request_group_id() and request_can_manage_group());

drop policy if exists "Admin can remove monthly payments"
  on public.monthly_payments;
create policy "Admin can remove monthly payments"
  on public.monthly_payments for delete to anon, authenticated
  using (group_id = request_group_id() and request_can_manage_group());

-- Remplit les places libres d'un créneau avec la rotation habituelle :
-- en priorité ceux qui ont le moins joué, puis ceux dont la dernière
-- partie est la plus ancienne.
create or replace function public.fill_session_roster(
  p_session_id uuid,
  p_max_players integer
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_group_id uuid;
  v_open_slots integer;
begin
  select group_id into v_group_id
  from sessions where id = p_session_id;
  if v_group_id is null then
    return;
  end if;

  select p_max_players - (
    (select count(*) from session_players where session_id = p_session_id)
    + (select count(*) from session_guests where session_id = p_session_id)
  ) into v_open_slots;

  if v_open_slots <= 0 then
    return;
  end if;

  insert into session_players (session_id, player_id)
  select p_session_id, ranked.id
  from (
    select
      p.id,
      count(sp.session_id) as game_count,
      max(s.played_on) as last_game,
      p.created_at
    from players p
    left join session_players sp on sp.player_id = p.id
    left join sessions s
      on s.id = sp.session_id and s.group_id = v_group_id
    where p.active
      and p.group_id = v_group_id
      and not exists (
        select 1 from session_players existing
        where existing.session_id = p_session_id
          and existing.player_id = p.id
      )
    group by p.id, p.created_at
    order by
      game_count asc,
      last_game asc nulls first,
      p.created_at asc,
      p.id asc
    limit v_open_slots
  ) ranked;
end;
$$;

create or replace function public.generate_pelote_sessions(
  p_weeks integer default 12,
  p_rebuild boolean default false
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_group_id uuid;
  v_meeting_day integer;
  v_meeting_time time;
  v_frequency_weeks integer;
  v_recurring boolean;
  v_max_players integer;
  v_interval_days integer;
  v_anchor_date date;
  v_first_date date;
  v_date date;
  v_session_id uuid;
  v_week integer;
begin
  v_group_id := request_group_id();
  if v_group_id is null then
    raise exception 'Lien de groupe invalide.';
  end if;

  if not request_can_manage_group() then
    raise exception 'Seul un administrateur peut recalculer le planning.';
  end if;

  if p_weeks < 1 or p_weeks > 52 then
    raise exception 'Le nombre de créneaux doit être compris entre 1 et 52.';
  end if;

  select
    meeting_day,
    meeting_time,
    frequency_weeks,
    recurring,
    case when sport = 'football' then 10 else 4 end,
    created_at::date
  into
    v_meeting_day,
    v_meeting_time,
    v_frequency_weeks,
    v_recurring,
    v_max_players,
    v_anchor_date
  from groups
  where id = v_group_id;

  if not v_recurring then
    raise exception 'Ce groupe utilise uniquement des créneaux à la demande.';
  end if;

  if (
    select count(*) from players
    where active and group_id = v_group_id
  ) < v_max_players then
    raise exception 'Il faut au moins % joueurs actifs.', v_max_players;
  end if;

  v_interval_days := 7 * v_frequency_weeks;
  v_anchor_date :=
    v_anchor_date
    + ((v_meeting_day - extract(dow from v_anchor_date)::integer + 7) % 7);
  v_first_date := v_anchor_date + (
    (
      greatest(0, current_date - v_anchor_date)
      + v_interval_days - 1
    ) / v_interval_days
  ) * v_interval_days;
  if v_first_date = current_date and localtime >= v_meeting_time then
    v_first_date := v_first_date + v_interval_days;
  end if;

  if p_rebuild then
    delete from sessions old_session
    where old_session.group_id = v_group_id
      and old_session.played_on >= current_date
      and old_session.manual = false
      and (
        extract(dow from old_session.played_on)::integer <> v_meeting_day
        or mod(old_session.played_on - v_anchor_date, v_interval_days) <> 0
      )
      and not exists (
        select 1 from session_players kept
        where kept.session_id = old_session.id and kept.locked
      )
      and not exists (
        select 1 from session_guests guest
        where guest.session_id = old_session.id
      );

    delete from session_players
    where session_id in (
      select id from sessions
      where group_id = v_group_id
        and played_on >= v_first_date
        and manual = false
    )
    and (
      locked = false
      or player_id not in (
        select id from players
        where active and group_id = v_group_id
      )
    );
  end if;

  for v_week in 0..(p_weeks - 1) loop
    v_date := v_first_date + (v_week * v_interval_days);

    insert into sessions (group_id, played_on)
    values (v_group_id, v_date)
    on conflict (group_id, played_on) do update
      set played_on = excluded.played_on
    returning id into v_session_id;

    -- Les créneaux annulés (comme les créneaux ajoutés) ne sont
    -- pas recomplétés lors des recalculs.
    if exists (
      select 1 from sessions
      where id = v_session_id and (manual or cancelled)
    ) then
      continue;
    end if;

    perform public.fill_session_roster(v_session_id, v_max_players);
  end loop;
end;
$$;

grant execute on function public.generate_pelote_sessions(integer, boolean)
  to anon, authenticated;

create or replace function public.cancel_recurring_session(p_session_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_group_id uuid;
begin
  v_group_id := request_group_id();
  if v_group_id is null then
    raise exception 'Lien de groupe invalide.';
  end if;
  if not request_can_manage_group() then
    raise exception 'Seul un administrateur peut annuler un créneau.';
  end if;

  if not exists (
    select 1 from sessions
    where id = p_session_id
      and group_id = v_group_id
      and not manual
      and not cancelled
      and (
        played_on > current_date
        or (
          played_on = current_date
          and coalesce(
            starts_at,
            (select meeting_time from groups where id = v_group_id),
            '18:00'::time
          ) > localtime
        )
      )
  ) then
    raise exception 'Seul un créneau régulier à venir peut être annulé.';
  end if;

  -- Le créneau disparaît du planning : sa composition est effacée pour ne
  -- pas fausser la rotation ni les présences.
  update sessions set cancelled = true where id = p_session_id;
  delete from session_players where session_id = p_session_id;
  delete from session_availability where session_id = p_session_id;
  delete from session_guests where session_id = p_session_id;
end;
$$;

revoke all on function public.cancel_recurring_session(uuid) from public;
grant execute on function public.cancel_recurring_session(uuid)
  to anon, authenticated;

create or replace function public.restore_cancelled_session(
  p_session_id uuid
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_group_id uuid;
begin
  v_group_id := request_group_id();
  if v_group_id is null then
    raise exception 'Lien de groupe invalide.';
  end if;
  if not request_can_manage_group() then
    raise exception 'Seul un administrateur peut rétablir un créneau.';
  end if;

  update sessions
  set cancelled = false
  where id = p_session_id
    and group_id = v_group_id
    and cancelled
    and not manual;

  -- Recomplète le créneau rétabli comme le ferait un recalcul.
  if found then
    perform public.fill_session_roster(
      p_session_id,
      case
        when (
          select sport from groups where id = v_group_id
        ) = 'football' then 10
        else 4
      end
    );
  end if;
end;
$$;

revoke all on function public.restore_cancelled_session(uuid) from public;
grant execute on function public.restore_cancelled_session(uuid)
  to anon, authenticated;

create or replace function public.delete_past_session(p_session_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_group_id uuid;
begin
  v_group_id := request_group_id();
  if v_group_id is null then
    raise exception 'Lien de groupe invalide.';
  end if;
  if not request_can_manage_group() then
    raise exception 'Seul un administrateur peut supprimer une partie passée.';
  end if;

  if not exists (
    select 1
    from public.sessions
    where id = p_session_id
      and group_id = v_group_id
      and (
        played_on < current_date
        or (
          played_on = current_date
          and coalesce(
            starts_at,
            (select meeting_time from public.groups where id = v_group_id),
            '18:00'::time
          ) <= localtime
        )
      )
  ) then
    raise exception 'Seule une partie déjà passée peut être supprimée.';
  end if;

  delete from public.sessions where id = p_session_id;
end;
$$;

revoke all on function public.delete_past_session(uuid) from public;
grant execute on function public.delete_past_session(uuid)
  to anon, authenticated;

create or replace function public.create_manual_session(
  p_played_on date,
  p_starts_at time
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_group_id uuid;
  v_session_id uuid;
begin
  v_group_id := request_group_id();
  if v_group_id is null then
    raise exception 'Lien de groupe invalide.';
  end if;

  if p_played_on is null or p_starts_at is null then
    raise exception 'Indiquez le jour et l''horaire.';
  end if;

  if p_played_on < current_date then
    raise exception 'Le créneau doit être aujourd''hui ou plus tard.';
  end if;

  -- Un créneau annulé peut être réutilisé pour un créneau ajouté.
  update sessions
  set manual = true, cancelled = false, starts_at = p_starts_at
  where group_id = v_group_id
    and played_on = p_played_on
    and cancelled
  returning id into v_session_id;

  if v_session_id is null then
    if exists (
      select 1 from sessions
      where group_id = v_group_id and played_on = p_played_on
    ) then
      raise exception 'Un créneau existe déjà ce jour-là.';
    end if;

    insert into sessions (group_id, played_on, manual, starts_at)
    values (v_group_id, p_played_on, true, p_starts_at)
    returning id into v_session_id;
  end if;

  return v_session_id;
end;
$$;

revoke all on function public.create_manual_session(date, time) from public;
grant execute on function public.create_manual_session(date, time)
  to anon, authenticated;

-- Gestion des administrateurs de groupe, réservée au super-administrateur.
create or replace function public.list_group_admins()
returns table (
  id uuid,
  login text,
  group_id uuid,
  group_name text,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = public
as $$
  select
    admins.token,
    admins.login,
    admins.group_id,
    groups.name,
    admins.created_at
  from app_admins admins
  join groups on groups.id = admins.group_id
  where request_is_super_admin()
  order by groups.created_at, admins.created_at;
$$;

revoke all on function public.list_group_admins() from public;
grant execute on function public.list_group_admins()
  to anon, authenticated;

create or replace function public.create_group_admin(
  p_group_id uuid,
  p_login text,
  p_password text
)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_token uuid;
begin
  if not request_is_super_admin() then
    raise exception
      'Seul le super-administrateur peut nommer un administrateur de groupe.';
  end if;
  if coalesce(trim(p_login), '') = '' or coalesce(p_password, '') = '' then
    raise exception 'Identifiant et mot de passe obligatoires.';
  end if;
  if char_length(p_password) < 8 then
    raise exception 'Le mot de passe doit contenir au moins 8 caractères.';
  end if;
  if not exists (select 1 from groups where id = p_group_id) then
    raise exception 'Groupe introuvable.';
  end if;
  if exists (
    select 1 from app_admins where lower(login) = lower(trim(p_login))
  ) then
    raise exception 'Cet identifiant est déjà utilisé.';
  end if;

  insert into app_admins (label, login, password_hash, group_id)
  values (
    'Administrateur de groupe',
    trim(p_login),
    crypt(p_password, gen_salt('bf')),
    p_group_id
  )
  returning token into v_token;

  return v_token;
end;
$$;

revoke all on function public.create_group_admin(uuid, text, text)
  from public;
grant execute on function public.create_group_admin(uuid, text, text)
  to anon, authenticated;

create or replace function public.delete_group_admin(p_admin_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not request_is_super_admin() then
    raise exception
      'Seul le super-administrateur peut retirer un administrateur de groupe.';
  end if;

  delete from app_admins
  where token = p_admin_id and group_id is not null;
end;
$$;

revoke all on function public.delete_group_admin(uuid) from public;
grant execute on function public.delete_group_admin(uuid)
  to anon, authenticated;
