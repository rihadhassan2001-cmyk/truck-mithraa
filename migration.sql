begin;
alter table expenses add column if not exists description text not null default '' check (length(description) <= 200),
  add column if not exists created_at timestamptz, add column if not exists cancelled_at timestamptz,
  add column if not exists cancelled_by uuid;
update expenses set created_at = at where created_at is null;
alter table expenses alter column created_at set default now(), alter column created_at set not null;
alter table expenses drop constraint if exists expenses_pay_check;
alter table expenses add constraint expenses_pay_check check (pay in ('Cash','UPI','Bank','Credit')),
  add constraint expenses_credit_check check ((pay = 'Credit') = (supplier_id is not null));
grant insert (description, at) on expenses to authenticated;
revoke delete on suppliers from authenticated;

create or replace function create_supplier(p_name text, p_nature text) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  if my_role() is null then raise exception 'No access'; end if;
  if coalesce(trim(p_name),'') = '' or coalesce(trim(p_nature),'') = '' then raise exception 'Supplier name and business nature are required'; end if;
  insert into suppliers (name, business_nature, created_by) values (trim(p_name), trim(p_nature), auth.uid()) on conflict do nothing;
  select id into v from suppliers where lower(trim(name)) = lower(trim(p_name));
  return v;
end $$;

create or replace function guard_expense() returns trigger language plpgsql security definer set search_path = public as $$
declare bal bigint;
begin
  if tg_op = 'INSERT' then
    new.created_at := now();
    if (new.at at time zone 'Asia/Kolkata')::date > (now() at time zone 'Asia/Kolkata')::date then raise exception 'Date cannot be in the future'; end if;
  elsif new.cancelled and not old.cancelled then
    new.cancelled_at := now(); new.cancelled_by := auth.uid();
    if old.pay = 'Credit' then
      perform 1 from suppliers where id = old.supplier_id for update;
      select coalesce((select sum(paise) from expenses where supplier_id = old.supplier_id and not cancelled),0)
           - coalesce((select sum(paise) from supplier_payments where supplier_id = old.supplier_id),0) into bal;
      if old.paise > bal then raise exception 'This purchase is already paid, so it cannot be removed'; end if;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists expenses_guard on expenses;
create trigger expenses_guard before insert or update on expenses for each row execute function guard_expense();

drop policy e_cancel on expenses;
create policy e_cancel on expenses for update
  using (my_role() = 'owner' or (my_role() = 'driver' and user_id = auth.uid() and created_at > now() - interval '24 hours'))
  with check (cancelled);

drop function if exists record_supplier_payment(uuid,integer,text,timestamptz,text);
create or replace function record_supplier_payment(p_id uuid, p_supplier_id uuid, p_paise integer, p_pay text, p_paid_at timestamptz, p_reference text)
returns uuid language plpgsql security definer set search_path = public as $$
declare bal bigint;
begin
  if my_role() is distinct from 'owner' then raise exception 'Only Owners can record supplier payments'; end if;
  if p_paise is null or p_paise <= 0 then raise exception 'Enter an amount above zero'; end if;
  if (p_paid_at at time zone 'Asia/Kolkata')::date > (now() at time zone 'Asia/Kolkata')::date then raise exception 'Date cannot be in the future'; end if;
  perform 1 from suppliers where id = p_supplier_id for update;
  if not found then raise exception 'Supplier not found'; end if;
  if exists (select 1 from supplier_payments where id = p_id) then return p_id; end if;
  select coalesce((select sum(paise) from expenses where supplier_id = p_supplier_id and not cancelled),0)
       - coalesce((select sum(paise) from supplier_payments where supplier_id = p_supplier_id),0) into bal;
  if p_paise > bal then raise exception 'Payment is more than the outstanding balance of Rs %', round(bal/100.0,2); end if;
  insert into supplier_payments (id,supplier_id,paise,pay,paid_at,reference,created_by)
    values (p_id,p_supplier_id,p_paise,p_pay,p_paid_at,coalesce(p_reference,''),auth.uid());
  return p_id;
end $$;
revoke all on function create_supplier(text,text), record_supplier_payment(uuid,uuid,integer,text,timestamptz,text), guard_expense() from public, anon;
grant execute on function create_supplier(text,text), record_supplier_payment(uuid,uuid,integer,text,timestamptz,text) to authenticated;
commit;
