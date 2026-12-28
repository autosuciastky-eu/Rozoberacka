-- Test pre 42: podkategória musí patriť ku kategórii, kategória k druhu vozidla; zdvojené podkategórie sú preč.
\set ON_ERROR_STOP 1
create or replace function pg_temp.ok(cond boolean, msg text) returns void language plpgsql as $$
begin if not coalesce(cond, false) then raise exception 'ZLYHAL: %', msg; end if; raise notice 'OK  %', msg; end $$;
create or replace function pg_temp.fails(q text, msg text) returns void language plpgsql as $$
begin
  begin execute q; raise exception 'ZLYHAL (prešlo): %', msg;
  exception when others then if sqlerrm like 'ZLYHAL%' then raise; end if; raise notice 'OK  % (%)', msg, sqlerrm; end;
end $$;

insert into auth.users (id, email) values ('a4200000-0000-0000-0000-000000000001', 'p42@test.invalid');
insert into public.sellers (id, name, city, seller_type) values ('a4200000-0000-0000-0000-000000000001', 'Predajca 42', 'Žilina', 'Súkromná osoba');
create temp table m42 as select (select id from public.models where name = 'Octavia II' limit 1) as octavia;
select pg_temp.ok((select octavia from m42) is not null, '42: model Octavia II je v katalógu');

-- správny inzerát prejde
insert into public.listings (seller_id, name, category_id, subcategory_id, model_id, year, oem, price, city, description, warranty, condition)
select 'a4200000-0000-0000-0000-000000000001', 'Predné svetlo 42', 'sv', (select id from public.subcategories where category_id = 'sv' and name = 'Predné svetlá'),
  octavia, 2008, '1Z1941015', 80, 'Žilina', 'Predné svetlo ľavé, funkčné, bez prasklín.', 'Bez záruky', 'Dobrý' from m42;
select pg_temp.ok((select vtype from public.listings where name = 'Predné svetlo 42') = 'osobne', '42: druh vozidla z modelu');

-- podkategória z inej kategórie
select pg_temp.fails(format($q$insert into public.listings (seller_id, name, category_id, subcategory_id, model_id, year, oem, price, city, description, warranty, condition)
  values ('a4200000-0000-0000-0000-000000000001', 'Zlé 42', 'sv', %s, %s, 2008, '1Z1941015', 80, 'Žilina', 'Popis dlhší ako dvadsať znakov.', 'Bez záruky', 'Dobrý')$q$,
  (select id from public.subcategories where category_id = 'motor' and name = 'Turbodúchadlá'), (select octavia from m42)), '42: podkategória z inej kategórie odmietnutá');
-- kategória len pre motorky na osobnom aute
select pg_temp.fails(format($q$insert into public.listings (seller_id, name, category_id, model_id, year, oem, price, city, description, warranty, condition)
  values ('a4200000-0000-0000-0000-000000000001', 'Zlé 42b', 'mrm', %s, 2008, '1Z1941015', 80, 'Žilina', 'Popis dlhší ako dvadsať znakov.', 'Bez záruky', 'Dobrý')$q$,
  (select octavia from m42)), '42: kategória pre motorky na osobnom aute odmietnutá');
-- zmena podkategórie na cudziu pri úprave
select pg_temp.fails(format('update public.listings set subcategory_id = %s where name = %L',
  (select id from public.subcategories where category_id = 'motor' and name = 'Turbodúchadlá'), 'Predné svetlo 42'), '42: úprava na cudziu podkategóriu odmietnutá');
-- počítanie zobrazení (update iného stĺpca) funguje
update public.listings set views = views + 1 where name = 'Predné svetlo 42';
select pg_temp.ok((select views from public.listings where name = 'Predné svetlo 42') = 1, '42: zobrazenie sa započíta');
-- univerzálny diel bez auta pre všetky vozidlá
insert into public.listings (seller_id, name, category_id, price, city, description, warranty, condition)
values ('a4200000-0000-0000-0000-000000000001', 'Kanister 42', 'ine', 10, 'Žilina', 'Kovový kanister na palivo 20 l.', 'Bez záruky', 'Dobrý');
select pg_temp.ok(exists (select 1 from public.listings where name = 'Kanister 42'), '42: univerzálny diel bez auta prejde');

-- zdvojené podkategórie
select pg_temp.ok(not exists (select 1 from public.subcategories where (category_id, name) in (('el', 'Rádiá a navigácie'), ('int', 'Pásy'),
  ('vyb', 'Ťažné zariadenia'), ('ine', 'Kľúče a ovládače'), ('bus', 'Sedadlá pre cestujúcich'), ('mrm', 'Kufre a nosiče'))), '42: zdvojené podkategórie zmazané');
select pg_temp.ok(exists (select 1 from public.subcategories where category_id = 'int' and name = 'Volanty'), '42: Volanty a airbagy → Volanty');
select pg_temp.ok((select count(*) from public.subcategories s join public.subcategories t on t.id < s.id and lower(t.name) = lower(s.name)
  join public.categories a on a.id = s.category_id join public.categories b on b.id = t.category_id
  where a.vtypes is null or b.vtypes is null or a.vtypes && b.vtypes) = 0, '42: žiadny rovnaký názov podkategórie v dvoch kategóriách pre ten istý druh vozidla');

-- zástupné číslo dielu
select pg_temp.fails(format($q$insert into public.listings (seller_id, name, category_id, model_id, year, oem, price, city, description, warranty, condition)
  values ('a4200000-0000-0000-0000-000000000001', 'Zlé 42c', 'sv', %s, 2008, '0000', 80, 'Žilina', 'Popis dlhší ako dvadsať znakov.', 'Bez záruky', 'Dobrý')$q$,
  (select octavia from m42)), '42: číslo dielu 0000 odmietnuté');
select pg_temp.fails($q$update public.listings set oem = '123456' where name = 'Predné svetlo 42'$q$, '42: zmena na 123456 odmietnutá');
