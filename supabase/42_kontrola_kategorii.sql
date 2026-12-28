-- 42 (28. 12. 2026): kontrola kategórií pri inzeráte a zdvojené podkategórie.
-- Spustiť raz v Supabase → SQL Editor (celý súbor naraz). Dá sa spustiť aj opakovane.
--
-- 1) Databáza doteraz neoverila, že podkategória patrí k zvolenej kategórii, ani že kategória je pre daný druh vozidla
--    (napr. „Rám, kapotáž a sedlo“ len pre motorky). Formulár to stráži, ale import alebo chyba v prehliadači nie.
--    Taký inzerát by kupujúci pri hľadaní podľa kategórie nenašiel. Kontrola beží pri novom inzeráte a pri zmene
--    kategórie, podkategórie, modelu alebo druhu vozidla (nie pri počítaní zobrazení – staré riadky to nezablokuje).
--    Zástupné číslo dielu („0000“, „123456“) sa už nedá uložiť – Google aj kupujúci potrebujú skutočné číslo zo štítku.
-- 2) Niektoré diely boli v dvoch kategóriách naraz (napr. „Rádiá a navigácie“ v Elektro aj „Rádiá a autorádiá“
--    v Audio a multimédiá). Predajca zaradil diel do jednej, kupujúci hľadal v druhej a nenašiel ho.
--    Zdvojené podkategórie sa zmažú – len ak ich nepoužíva žiadny inzerát; niektoré sa len premenujú.

create or replace function public.listing_required() returns trigger
language plpgsql set search_path = public as $$
declare u boolean; vts text[]; cname text; sn text; scat text; k text; tire boolean; disk boolean;
begin
  select universal, vtypes, name into u, vts, cname from public.categories where id = new.category_id;
  if new.model_id is not null then
    select brand_id, vehicle_type into new.brand_id, new.vtype from public.models where id = new.model_id;
  end if;
  if tg_op = 'INSERT' or new.category_id is distinct from old.category_id or new.subcategory_id is distinct from old.subcategory_id
     or new.model_id is distinct from old.model_id or new.vtype is distinct from old.vtype or new.oem is distinct from old.oem then
    if new.subcategory_id is not null then
      select category_id into scat from public.subcategories where id = new.subcategory_id;
      if scat is distinct from new.category_id then
        raise exception 'Podkategória nepatrí k zvolenej kategórii – vyberte ju znova.' using errcode = 'check_violation';
      end if;
    end if;
    if new.oem is not null and (upper(regexp_replace(new.oem, '[^A-Za-z0-9]', '', 'g')) ~ '^(.)\1+$'
        or upper(regexp_replace(new.oem, '[^A-Za-z0-9]', '', 'g')) in ('0123', '01234', '012345', '0123456', '1234', '12345', '123456', '1234567', '12345678', '123456789', '1234567890')) then
      raise exception 'Zadajte skutočné číslo dielu zo štítku (nie „0000“).' using errcode = 'check_violation';
    end if;
    if vts is not null and cardinality(vts) > 0 and new.vtype is not null and not (new.vtype = any (vts)) then
      raise exception 'Kategória „%“ nie je pre tento druh vozidla – vyberte inú kategóriu.', cname using errcode = 'check_violation';
    end if;
  end if;
  if not coalesce(u, false) then
    if new.brand_id is null then raise exception 'Vyberte značku vozidla.' using errcode = 'check_violation'; end if;
    if new.model_id is null then raise exception 'Vyberte model vozidla.' using errcode = 'check_violation'; end if;
    if new.year is null then raise exception 'Vyberte ročník vozidla.' using errcode = 'check_violation'; end if;
    -- oem_key je generovaný stĺpec, v triggri ešte nie je vypočítaný – počítame z oem
    if new.oem is not null and char_length(regexp_replace(new.oem, '[^A-Za-z0-9]', '', 'g')) < 4 then
      raise exception 'Zadajte číslo dielu (OEM) – aspoň 4 písmená alebo číslice.' using errcode = 'check_violation';
    end if;
  end if;
  if new.category_id = 'kol' then
    if new.subcategory_id is null then
      raise exception 'Vyberte, čo predávate (pneumatiky, disky, kolesá…).' using errcode = 'check_violation';
    end if;
    select name into sn from public.subcategories where id = new.subcategory_id;
    k := case when sn like 'Pneumatiky%' then 'pneu' when sn like 'Disky%' then 'disk'
              when sn in ('Kolesá s pneumatikami', 'Rezervné a dojazdové kolesá') then 'kolesa' else 'ine' end;
    tire := coalesce(new.specs ->> 'tw', '') <> '' and coalesce(new.specs ->> 'tp', '') <> '' and coalesce(new.specs ->> 'rd', '') <> '';
    disk := coalesce(new.specs ->> 'pcd', '') <> '' and coalesce(new.specs ->> 'rd', '') <> '';
    if k = 'pneu' and not tire then
      raise exception 'Zadajte rozmer pneumatiky (šírka, profil, priemer).' using errcode = 'check_violation';
    end if;
    if k = 'disk' and not disk then
      raise exception 'Zadajte rozteč skrutiek a priemer disku.' using errcode = 'check_violation';
    end if;
    if k = 'kolesa' and not tire and not disk then
      raise exception 'Zadajte rozmer pneumatiky (šírka, profil, priemer) alebo disku (rozteč, priemer).' using errcode = 'check_violation';
    end if;
    if sn = 'Puklice' and coalesce(new.specs ->> 'rd', '') = '' then
      raise exception 'Zadajte priemer puklíc (napr. 15").' using errcode = 'check_violation';
    end if;
  end if;
  return new;
end $$;

-- Zdvojené podkategórie: zmazať (ak ich nepoužíva žiadny inzerát). V zátvorke, kam diel patrí.
delete from public.subcategories s
using (values
  ('el',  'Rádiá a navigácie'),        -- Audio, navigácia a multimédiá → Rádiá a autorádiá / Navigácie a displeje
  ('int', 'Pásy'),                     -- Airbagy a bezpečnosť → Bezpečnostné pásy a predpínače
  ('vyb', 'Ťažné zariadenia'),         -- Ťažné zariadenia a nosiče → Ťažné zariadenia
  ('vyb', 'Strešné nosiče a boxy'),    -- Ťažné zariadenia a nosiče → Strešné nosiče a priečniky / Strešné boxy
  ('vyb', 'Držiaky bicyklov'),         -- Ťažné zariadenia a nosiče → Nosiče bicyklov
  ('ine', 'Kľúče a ovládače'),         -- Elektro → Kľúče a imobilizéry
  ('bus', 'Sedadlá pre cestujúcich'),  -- Interiér autobusu → Sedadlá cestujúcich
  ('mrm', 'Kufre a nosiče'),          -- Kufre, nosiče a ochrana motorky
  ('mrm', 'Nádrže')                    -- Palivo a výfuk → Nádrže (platí aj pre motorky)
) d(cat, name)
where s.category_id = d.cat and s.name = d.name
  and not exists (select 1 from public.listings l where l.subcategory_id = s.id);

-- Karoséria (dvere, kapoty, prahy…) nie je pre motorky – tie majú „Rám, kapotáž a sedlo“ (aj blatníky).
update public.categories set vtypes = '{osobne,veterany,dodavky,nakladne,autobusy}'
where id = 'kar' and vtypes is null
  and not exists (select 1 from public.listings where category_id = 'kar' and vtype = 'motorky');

-- Premenovať, aby sa neprekrývali s inou kategóriou
update public.subcategories set name = 'Volanty' where category_id = 'int' and name = 'Volanty a airbagy';   -- airbagy majú vlastnú kategóriu
update public.subcategories set name = 'Náradie, zdviháky a kľúče na kolesá' where category_id = 'vyb' and name = 'Rezervné kolesá a náradie';   -- kolesá sú v Pneumatiky a disky
update public.subcategories set name = 'Vonkajšie slnečné clony' where category_id = 'nkb' and name = 'Slnečné clony';   -- vnútorné sú v Interiéri

-- Kontrola: má vyjsť 0 a 0 (žiadny inzerát s podkategóriou z inej kategórie ani s kategóriou pre iný druh vozidla).
select
  (select count(*) from public.listings l join public.subcategories s on s.id = l.subcategory_id where s.category_id <> l.category_id) as zla_podkategoria,
  (select count(*) from public.listings l join public.categories c on c.id = l.category_id
     where c.vtypes is not null and l.vtype is not null and not (l.vtype = any (c.vtypes))) as zly_druh_vozidla;
