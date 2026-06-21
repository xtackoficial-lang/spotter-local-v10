-- ============================================================
-- SPOTTER LOCAL — Script SQL completo (v2.9)
-- Executa no Supabase: SQL Editor → New Query → Cola tudo → Run
--
-- Este script corrige e substitui versões anteriores: as tabelas
-- "payments" e "analytics" foram adicionadas (faltavam), "reviews"
-- foi corrigida para bater com as colunas que o código já usa, e
-- as 3 funções RPC chamadas pelo código (increment_analytic,
-- increment_helpful, update_business_rating) foram criadas —
-- antes não existiam, por isso essas chamadas falhavam sempre.
-- ============================================================

-- TABELA: profiles
-- (Nota: o tipo de conta — pessoal/comercial — é guardado no
-- user_metadata do Supabase Auth via supabase.auth.updateUser(),
-- não nesta tabela. Esta tabela existe para uso futuro/opcional.)
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  profile_type text check (profile_type in ('personal','business')),
  name text,
  email text,
  city text,
  country text,
  phone text,
  created_at timestamptz default now()
);
alter table public.profiles enable row level security;
create policy "Utilizador vê o seu perfil" on public.profiles
  for all using (auth.uid() = id);

-- TABELA: businesses
create table if not exists public.businesses (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid references auth.users(id) on delete cascade,
  business_name text not null,
  category text,
  city text,
  country text,
  address text,
  phone text,
  description text,
  website text,
  hours_open text default '08:00',
  hours_close text default '18:00',
  always_open boolean default false,
  cover_image text,
  gallery text[] default '{}',
  verified boolean default false,
  plan_id text check (plan_id in ('starter','pro','premium')) default 'starter',
  plan_status text check (plan_status in ('active','trial','overdue','blocked')) default 'trial',
  plan_renews_at timestamptz,
  payment_method text,
  last_payment_at timestamptz,
  lat double precision,
  lng double precision,
  rating numeric(3,2) default 0,
  reviews_count int default 0,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table public.businesses enable row level security;
create policy "Dono gere o seu negócio" on public.businesses
  for all using (auth.uid() = owner_id);
create policy "Todos vêem negócios activos" on public.businesses
  for select using (plan_status in ('active','trial'));

-- TABELA: products
create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  business_id uuid references public.businesses(id) on delete cascade,
  name text not null,
  description text,
  price numeric(10,2) default 0,
  currency text default 'MZN',
  category text,
  image_url text,
  available boolean default true,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table public.products enable row level security;
create policy "Dono gere produtos" on public.products
  for all using (
    auth.uid() = (select owner_id from public.businesses where id = business_id)
  );
create policy "Todos vêem produtos disponíveis" on public.products
  for select using (available = true);

-- TABELA: reviews
-- Corrigida para bater com src/lib/reviews-db.ts: o código usa
-- author_id/author_name (não user_id), text (não comment), e
-- precisa de verified/helpful/reported para os botões "útil" e
-- "reportar" e para o selo de comprador verificado.
create table if not exists public.reviews (
  id uuid primary key default gen_random_uuid(),
  business_id uuid references public.businesses(id) on delete cascade,
  author_id uuid references auth.users(id) on delete cascade,
  author_name text not null default 'Visitante',
  rating int check (rating between 1 and 5) not null,
  text text not null,
  verified boolean default false,
  helpful int default 0,
  reported boolean default false,
  created_at timestamptz default now()
);
alter table public.reviews enable row level security;
create policy "Utilizador gere as suas reviews" on public.reviews
  for all using (auth.uid() = author_id);
create policy "Todos vêem reviews não reportadas" on public.reviews
  for select using (reported = false);

-- TABELA: messages
create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  business_id uuid references public.businesses(id) on delete cascade,
  sender_id uuid references auth.users(id) on delete cascade,
  receiver_id uuid references auth.users(id) on delete cascade,
  text text not null,
  read boolean default false,
  created_at timestamptz default now()
);
alter table public.messages enable row level security;
create policy "Apenas participantes vêem mensagens" on public.messages
  for all using (
    auth.uid() = sender_id or auth.uid() = receiver_id
  );

-- TABELA: payments
-- Nova — faltava por completo. Corresponde ao que src/lib/payments-db.ts
-- já espera: pedidos de pagamento M-Pesa/e-Mola/manual com referência
-- única, prazo de expiração e referência do operador para confirmação.
create table if not exists public.payments (
  id uuid primary key default gen_random_uuid(),
  business_id uuid references public.businesses(id) on delete cascade,
  merchant_ref text not null,
  plan_id text check (plan_id in ('starter','pro','premium')) not null,
  amount numeric(10,2) not null,
  currency text default 'MZN',
  method text check (method in ('mpesa','emola','manual')) not null,
  phone text,
  status text check (status in ('pending','confirmed','failed','expired')) default 'pending',
  operator_ref text,
  confirmed_at timestamptz,
  fail_reason text,
  created_at timestamptz default now(),
  expires_at timestamptz not null
);
alter table public.payments enable row level security;
create policy "Dono gere os seus pagamentos" on public.payments
  for all using (
    auth.uid() = (select owner_id from public.businesses where id = business_id)
  );

-- TABELA: analytics
-- Substitui "analytics_events": o código (src/lib/analytics-db.ts) não
-- regista eventos individuais, agrega contadores por dia e por negócio.
create table if not exists public.analytics (
  id uuid primary key default gen_random_uuid(),
  business_id uuid references public.businesses(id) on delete cascade,
  date date not null,
  views int default 0,
  clicks int default 0,
  messages int default 0,
  map_pins int default 0,
  unique (business_id, date)
);
alter table public.analytics enable row level security;
create policy "Dono vê os seus analytics" on public.analytics
  for select using (
    auth.uid() = (select owner_id from public.businesses where id = business_id)
  );
create policy "Qualquer um regista evento via função" on public.analytics
  for insert with check (true);
create policy "Qualquer um actualiza contagem via função" on public.analytics
  for update using (true);

-- ============================================================
-- FUNÇÕES RPC — chamadas pelo código mas que não existiam
-- ============================================================

-- increment_analytic: usada em trackEvent() (analytics-db.ts) para
-- somar +1 ao contador certo (views/clicks/messages/mapPin) no dia.
create or replace function public.increment_analytic(
  p_business_id uuid,
  p_date date,
  p_type text
) returns void
language plpgsql
security definer
as $$
begin
  insert into public.analytics (business_id, date, views, clicks, messages, map_pins)
  values (
    p_business_id,
    p_date,
    case when p_type = 'view' then 1 else 0 end,
    case when p_type = 'click' then 1 else 0 end,
    case when p_type = 'message' then 1 else 0 end,
    case when p_type = 'mapPin' then 1 else 0 end
  )
  on conflict (business_id, date) do update set
    views = public.analytics.views + (case when p_type = 'view' then 1 else 0 end),
    clicks = public.analytics.clicks + (case when p_type = 'click' then 1 else 0 end),
    messages = public.analytics.messages + (case when p_type = 'message' then 1 else 0 end),
    map_pins = public.analytics.map_pins + (case when p_type = 'mapPin' then 1 else 0 end);
end;
$$;

-- increment_helpful: usada em markHelpful() (reviews-db.ts) quando
-- alguém marca uma avaliação como "útil".
create or replace function public.increment_helpful(
  p_review_id uuid
) returns void
language plpgsql
security definer
as $$
begin
  update public.reviews
  set helpful = helpful + 1
  where id = p_review_id;
end;
$$;

-- update_business_rating: usada em submitReview() (reviews-db.ts)
-- para recalcular a média e o total de avaliações do negócio depois
-- de uma nova review ser inserida.
create or replace function public.update_business_rating(
  p_business_id uuid
) returns void
language plpgsql
security definer
as $$
begin
  update public.businesses b
  set
    rating = coalesce((
      select round(avg(r.rating)::numeric, 2)
      from public.reviews r
      where r.business_id = p_business_id and r.reported = false
    ), 0),
    reviews_count = (
      select count(*)
      from public.reviews r
      where r.business_id = p_business_id and r.reported = false
    )
  where b.id = p_business_id;
end;
$$;

-- REALTIME
alter publication supabase_realtime add table public.messages;
alter publication supabase_realtime add table public.businesses;

-- ============================================================
-- FIM DO SCRIPT
-- ============================================================
