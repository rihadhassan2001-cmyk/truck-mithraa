begin;
alter table supplier_payments add column if not exists deleted_at timestamptz, add column if not exists deleted_by uuid;
alter table expenses add column if not exists bill_no text not null default '' check (length(bill_no) <= 40);
grant insert (bill_no) on expenses to authenticated;

-- Deleted payments stop counting everywhere
do $$ declare f text; begin
  for f in select pg_get_functiondef(oid) from pg_proc where pronamespace='public'::regnamespace and proname in ('guard_expense','record_supplier_payment') loop
    if position('deleted_at is null' in f) = 0 then
      f := regexp_replace(f, 'from supplier_payments where supplier_id = (old\.supplier_id|p_supplier_id)', 'from supplier_payments where deleted_at is null and supplier_id = \1', 'g');
      if position('deleted_at is null' in f) = 0 then raise exception 'Function differs from expected; nothing was changed'; end if;
      execute f;
    end if;
  end loop;
end $$;

create or replace view supplier_balances with (security_invoker=true) as
select id as supplier_id, name, business_nature, c as total_credit_paise, p as total_paid_paise, c - p as outstanding_paise
from (select s.*,
  coalesce((select sum(paise) from expenses e where e.supplier_id=s.id and e.pay='Credit' and not e.cancelled),0)::bigint c,
  coalesce((select sum(paise) from supplier_payments x where x.supplier_id=s.id and x.deleted_at is null),0)::bigint p
  from suppliers s) t;
create or replace view supplier_ledger with (security_invoker=true) as
select supplier_id, at as transaction_date, 'Credit Purchase'::text as description, vehicle, 0::bigint as debit_paise, paise::bigint as credit_paise, id as reference_id, 'expense'::text as reference_type
from expenses where pay='Credit' and supplier_id is not null and not cancelled
union all
select supplier_id, paid_at, 'Supplier Payment', '', paise::bigint, 0, id, 'payment' from supplier_payments where deleted_at is null;

create or replace function delete_supplier_payment(p_id uuid) returns void language plpgsql security definer set search_path = public as $$
declare s uuid;
begin
  if my_role() is distinct from 'owner' then raise exception 'Only Owners can delete payments'; end if;
  select supplier_id into s from supplier_payments where id = p_id;
  perform 1 from suppliers where id = s for update;
  update supplier_payments set deleted_at = now(), deleted_by = auth.uid() where id = p_id and deleted_at is null;
  if not found then raise exception 'Payment not found or already deleted'; end if;
end $$;

create or replace function delete_supplier(p_id uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  if my_role() is distinct from 'owner' then raise exception 'Only Owners can delete suppliers'; end if;
  perform 1 from suppliers where id = p_id for update;
  if exists (select 1 from expenses where supplier_id = p_id) or exists (select 1 from supplier_payments where supplier_id = p_id) then
    raise exception 'This supplier has purchase or payment records (including removed ones), so it cannot be deleted';
  end if;
  delete from suppliers where id = p_id;
end $$;
revoke all on function delete_supplier_payment(uuid), delete_supplier(uuid) from public, anon;
grant execute on function delete_supplier_payment(uuid), delete_supplier(uuid) to authenticated;

-- Rename a type: old entries show the new name; amounts are untouched. Used types still cannot be deleted.
alter table expenses drop constraint expenses_type_fkey,
  add constraint expenses_type_fkey foreign key (type) references expense_types(name) on update cascade;
grant update (name) on expense_types to authenticated;
drop policy if exists t_edit on expense_types;
create policy t_edit on expense_types for update using (my_role() = 'owner') with check (my_role() = 'owner');
commit;
