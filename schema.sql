-- Household finance: every table is prefixed fin_ so it can share a Supabase project.
create schema if not exists fin_private;

create table public.fin_households(
  id uuid primary key default gen_random_uuid(),
  people jsonb not null default '["Me","Partner"]',
  settings jsonb not null default '{}',
  invite_code text not null unique default encode(extensions.gen_random_bytes(8),'hex'),
  created_at timestamptz not null default now());
create table public.fin_members(
  household_id uuid not null references public.fin_households on delete cascade,
  user_id uuid not null unique references auth.users on delete cascade,
  person smallint not null check (person in (0,1)),
  primary key(household_id,user_id), unique(household_id,person));

create table public.fin_currencies(
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.fin_households on delete cascade,
  code text not null check (length(code) between 1 and 12),
  name text not null, decimals smallint not null default 2 check (decimals between 0 and 8),
  is_base boolean not null default false,
  rate numeric check (rate>0), rate_in text, rate_inv boolean not null default false, rate_at timestamptz,
  created_at timestamptz not null default now(),
  unique(household_id,code));
create table public.fin_accounts(
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.fin_households on delete cascade,
  name text not null, owner smallint not null default 2 check (owner in (0,1,2)), -- 2 = joint
  currency text not null, kind text not null check (kind in ('daily','savings')),
  opening numeric not null default 0, budget smallint check (budget in (0,1)),
  archived boolean not null default false, sort int not null default 0,
  created_at timestamptz not null default now(),
  unique(household_id,id),
  foreign key(household_id,currency) references public.fin_currencies(household_id,code));
create table public.fin_categories(
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.fin_households on delete cascade,
  name text not null, kind text not null check (kind in ('expense','income')),
  sort int not null default 0, archived boolean not null default false,
  created_at timestamptz not null default now(), unique(household_id,id));
create table public.fin_tx(
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.fin_households on delete cascade,
  type text not null check (type in ('expense','income','transfer')),
  date date not null, account_id uuid not null, amount numeric not null check (amount>0),
  to_account_id uuid, to_amount numeric check (to_amount>0),
  category_id uuid, note text not null default '',
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  check ((type='transfer')=(to_account_id is not null and to_amount is not null)),
  check (to_account_id is distinct from account_id),
  foreign key(household_id,account_id) references public.fin_accounts(household_id,id),
  foreign key(household_id,to_account_id) references public.fin_accounts(household_id,id),
  foreign key(household_id,category_id) references public.fin_categories(household_id,id));
create table public.fin_businesses(
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.fin_households on delete cascade,
  name text not null, currency text not null, sort int not null default 0,
  created_at timestamptz not null default now(), unique(household_id,id),
  foreign key(household_id,currency) references public.fin_currencies(household_id,code));
create table public.fin_entries(
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.fin_households on delete cascade,
  business_id uuid not null, type text not null check (type in ('expense','income','note')),
  date date not null, amount numeric check (amount>0), contact text not null default '', note text not null default '',
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  check ((type='note')=(amount is null)),
  foreign key(household_id,business_id) references public.fin_businesses(household_id,id) on delete cascade);

create index on public.fin_tx(household_id,account_id);
create index on public.fin_tx(household_id,to_account_id);
create index on public.fin_tx(household_id,category_id);
create index on public.fin_entries(household_id,business_id);
create index on public.fin_accounts(household_id,currency);
create index on public.fin_businesses(household_id,currency);

create function fin_private.my_household() returns uuid language sql stable security definer set search_path='' as
$$ select household_id from public.fin_members where user_id=(select auth.uid()) $$;
revoke all on function fin_private.my_household() from public;
grant usage on schema fin_private to authenticated;
grant execute on function fin_private.my_household() to authenticated;

do $$ declare t text; begin
  foreach t in array array['fin_households','fin_members','fin_currencies','fin_accounts','fin_categories','fin_tx','fin_businesses','fin_entries'] loop
    execute format('alter table public.%I enable row level security',t);
    execute format('revoke all on public.%I from anon, authenticated',t);
  end loop;
  foreach t in array array['fin_currencies','fin_accounts','fin_categories','fin_tx','fin_businesses','fin_entries'] loop
    execute format('grant select,insert,update,delete on public.%I to authenticated',t);
    execute format('create policy "own household" on public.%I for all to authenticated using (household_id=(select fin_private.my_household())) with check (household_id=(select fin_private.my_household()))',t);
  end loop; end $$;
grant select, update(people,settings) on public.fin_households to authenticated;
create policy "own household read" on public.fin_households for select to authenticated using (id=(select fin_private.my_household()));
create policy "own household edit" on public.fin_households for update to authenticated using (id=(select fin_private.my_household())) with check (id=(select fin_private.my_household()));
grant select on public.fin_members to authenticated;
create policy "own household" on public.fin_members for select to authenticated using (household_id=(select fin_private.my_household()));

create function public.fin_create_household(me text, partner text) returns uuid language plpgsql security definer set search_path='' as $$
declare h uuid; n text; i int:=0;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  insert into public.fin_households(people) values (jsonb_build_array(left(me,40),left(partner,40))) returning id into h;
  insert into public.fin_members values (h,auth.uid(),0);
  insert into public.fin_currencies(household_id,code,name,decimals,is_base,rate_in,rate_inv) values
    (h,'EUR','Euro',2,true,null,false),(h,'TOMAN','Toman',0,false,'EUR',true),(h,'GOLD','Gold (gram)',3,false,'TOMAN',false);
  foreach n in array array['Groceries','Eating out','Rent','Bills','Transport','Health','Clothes','Fun','Gifts','Other'] loop
    insert into public.fin_categories(household_id,name,kind,sort) values (h,n,'expense',i); i:=i+1; end loop;
  foreach n in array array['Salary','Scholarship','Business','Gift','Other'] loop
    insert into public.fin_categories(household_id,name,kind,sort) values (h,n,'income',i); i:=i+1; end loop;
  insert into public.fin_businesses(household_id,name,currency,sort) values (h,'YouTube','EUR',0),(h,'Candle shop','TOMAN',1);
  return h;
end $$;
-- An invite code works once: a household holds two people at most.
create function public.fin_join_household(code text) returns uuid language plpgsql security definer set search_path='' as $$
declare h uuid;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select id into h from public.fin_households where invite_code=lower(trim(code)) for update;
  if h is null or (select count(*) from public.fin_members where household_id=h)>=2 then raise exception 'This invite code is not valid'; end if;
  insert into public.fin_members values (h,auth.uid(),1);
  return h;
end $$;
revoke all on function public.fin_create_household(text,text), public.fin_join_household(text) from public, anon;
grant execute on function public.fin_create_household(text,text), public.fin_join_household(text) to authenticated;
