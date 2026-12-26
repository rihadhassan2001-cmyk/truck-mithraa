-- Run once in Supabase > SQL Editor.
create table profiles (id uuid primary key references auth.users, name text not null,
  role text not null check (role in ('owner','driver')));
create table expense_types (name text primary key check (length(name) between 1 and 24), sort int not null default 100);
create table expenses (id uuid primary key, user_id uuid not null default auth.uid() references profiles,
  type text not null references expense_types, paise int not null check (paise > 0),
  pay text not null check (pay in ('Cash','UPI','Bank')), vehicle text not null default '' check (length(vehicle) <= 15),
  at timestamptz not null default now(), cancelled boolean not null default false);
insert into expense_types select t, n from unnest(array['Diesel','Challan','Toll','Forest royalty','Permit','Repair',
  'Spare parts','Service','Driver pay','Food & travel','Loading','Parking','Insurance & papers','Other'])
  with ordinality as x(t,n);

create function my_role() returns text language sql stable security definer set search_path = public
  as $$ select role from profiles where id = auth.uid() $$;

alter table profiles enable row level security;
alter table expense_types enable row level security;
alter table expenses enable row level security;
revoke all on profiles, expense_types, expenses from anon, authenticated;
grant select on profiles, expense_types, expenses to authenticated;
grant insert, delete on expense_types to authenticated;
grant insert (id,type,paise,pay,vehicle), update (cancelled) on expenses to authenticated;

create policy p_read on profiles for select using (id = auth.uid() or my_role() = 'owner');
create policy t_read on expense_types for select using (my_role() is not null);
create policy t_add on expense_types for insert with check (my_role() = 'owner');
create policy t_del on expense_types for delete using (my_role() = 'owner');
create policy e_read on expenses for select using (my_role() = 'owner' or (my_role() = 'driver' and user_id = auth.uid()));
create policy e_add on expenses for insert with check (my_role() is not null and user_id = auth.uid());
-- Owner can remove anything; a driver can remove their own entry for 24 hours. Nobody can un-remove.
create policy e_cancel on expenses for update
  using (my_role() = 'owner' or (my_role() = 'driver' and user_id = auth.uid() and at > now() - interval '24 hours'))
  with check (cancelled);

-- AFTER adding users in Authentication > Users, give each one access (edit and run):
-- insert into profiles select id, 'Your name', 'owner'  from auth.users where email = 'you@example.com';
-- insert into profiles select id, 'Ravi',      'driver' from auth.users where email = 'ravi@example.com';
