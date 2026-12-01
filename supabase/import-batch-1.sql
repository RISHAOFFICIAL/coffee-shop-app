-- Cupmarks, Supabase import: Detroit directory batch 1 (10 verified shops)
-- Generated Dec 1, 2026 from CoffeeShopApp/Resources/detroit-shops-batch-1.json.
-- Run AFTER schema.sql. Idempotent: re-running updates rows by id instead of duplicating.
-- Prepared ahead of project creation; nothing has been loaded into Supabase yet.

insert into public.shops
    (id, name, address, neighborhood, latitude, longitude, kind, hours, tags,
     photo_url, photo_rights, source, last_verified_date, is_published)
values
    ('3570afb5-26f7-4de3-a289-f92e9ed7f80a', 'Anthology Coffee', '1948 Division St, Detroit, MI 48207', 'Eastern Market', 42.3488, -83.03606, 'independent', '{"fri":{"close":"17:00","open":"07:00"},"mon":{"close":"17:00","open":"07:00"},"sat":{"close":"16:00","open":"07:00"},"sun":{"close":"16:00","open":"08:00"},"thu":{"close":"17:00","open":"07:00"},"tue":{"close":"17:00","open":"07:00"},"wed":{"close":"17:00","open":"07:00"}}'::jsonb, array['roaster']::text[], null, null, 'anthologycoffee.com listing, Corner, Giftly, vereda.guide', '2026-11-18', true),
    ('a582270f-c6b7-4137-8eb1-b1b2aaf922d8', 'Madcap Coffee', '1413 Farmer St, Detroit, MI 48226', 'Downtown', 42.33464, -83.04805, 'chain', '{"fri":{"close":"16:00","open":"08:00"},"mon":{"close":"16:00","open":"08:00"},"sat":{"close":"18:00","open":"08:00"},"sun":{"close":"16:00","open":"08:00"},"thu":{"close":"16:00","open":"08:00"},"tue":{"close":"16:00","open":"08:00"},"wed":{"close":"16:00","open":"08:00"}}'::jsonb, array['roaster']::text[], null, null, 'madcapcoffee.com listing, worldcoffeemap.com (verified Oct 13, 2026), Wanderlog, Roadtrippers', '2026-11-18', true),
    ('6825c1ef-78f9-42ce-a45b-d7d15611a59a', 'Dessert Oasis Coffee Roasters', '1220 Griswold St, Detroit, MI 48226', 'Downtown', 42.33301, -83.04901, 'chain', '{"fri":{"close":"21:00","open":"07:00"},"mon":{"close":"21:00","open":"07:00"},"sat":{"close":"21:00","open":"07:00"},"sun":{"close":"20:00","open":"09:00"},"thu":{"close":"21:00","open":"07:00"},"tue":{"close":"21:00","open":"07:00"},"wed":{"close":"21:00","open":"07:00"}}'::jsonb, array['roaster']::text[], null, null, 'Shop website docr.coffee (Detroit cafe page), Wanderlog, Roadtrippers', '2026-11-18', true),
    ('59237d90-a458-4d9f-9083-4285e7efaf42', 'The Congregation', '9321 Rosa Parks Blvd, Detroit, MI 48206', 'Boston Edison', 42.37752, -83.10053, 'independent', '{"fri":{"close":"21:00","open":"08:00"},"mon":null,"sat":{"close":"21:00","open":"09:00"},"sun":{"close":"18:00","open":"09:00"},"thu":{"close":"21:00","open":"08:00"},"tue":{"close":"21:00","open":"08:00"},"wed":{"close":"21:00","open":"08:00"}}'::jsonb, '{}'::text[], null, null, 'thecongregationdetroit.com listing, TripAdvisor, Wanderlog, restaurantji (updated Nov 12, 2026)', '2026-11-18', true),
    ('9b919280-35e1-4721-90b2-9533b5feded8', 'Roasting Plant Detroit', '660 Woodward Ave, Detroit, MI 48226', 'Downtown', 42.33124, -83.04566, 'chain', '{"fri":{"close":"17:30","open":"07:00"},"mon":{"close":"17:30","open":"07:00"},"sat":{"close":"19:00","open":"09:00"},"sun":{"close":"17:00","open":"09:00"},"thu":{"close":"17:30","open":"07:00"},"tue":{"close":"17:30","open":"07:00"},"wed":{"close":"17:30","open":"07:00"}}'::jsonb, array['roaster']::text[], null, null, 'Shop website roastingplant.com/locations, Wanderlog, TripAdvisor, Roadtrippers', '2026-11-18', true),
    ('3f445f00-5757-4375-aad2-684550103fdf', 'Alba', '2124 Michigan Ave, Detroit, MI 48216', 'Corktown', 42.33165, -83.0756, 'independent', '{"fri":{"close":"18:00","open":"07:00"},"mon":{"close":"17:00","open":"07:00"},"sat":{"close":"18:00","open":"08:00"},"sun":{"close":"16:00","open":"08:00"},"thu":{"close":"17:00","open":"07:00"},"tue":{"close":"17:00","open":"07:00"},"wed":{"close":"17:00","open":"07:00"}}'::jsonb, '{}'::text[], null, null, 'alba-coffee.com listing, Wanderlog, Shooki review (June 2026), restaurantji', '2026-11-18', true),
    ('5645eb38-9b36-4f5d-ad99-abfe1b013a23', 'James Oliver Coffee', '1236 Michigan Ave, Detroit, MI 48226', 'Corktown', 42.33177, -83.0629, 'chain', '{"fri":{"close":"15:00","open":"07:00"},"mon":{"close":"15:00","open":"07:00"},"sat":{"close":"15:00","open":"07:00"},"sun":{"close":"15:00","open":"07:00"},"thu":{"close":"15:00","open":"07:00"},"tue":{"close":"15:00","open":"07:00"},"wed":{"close":"15:00","open":"07:00"}}'::jsonb, array['roaster']::text[], null, null, 'Shop website jamesolivercoffee.com/cafe, Wanderlog, Shooki review (May 2026), restaurantji', '2026-11-18', true),
    ('d923308c-1d32-4906-aa64-ce8570ca4635', 'Yellow Light Coffee and Donuts', '14447 E Jefferson Ave, Detroit, MI 48215', 'Jefferson-Chalmers', 42.37358, -82.94344, 'chain', '{"fri":{"close":"14:00","open":"07:00"},"mon":{"close":"14:00","open":"07:00"},"sat":{"close":"15:00","open":"08:00"},"sun":{"close":"15:00","open":"08:00"},"thu":{"close":"14:00","open":"07:00"},"tue":{"close":"14:00","open":"07:00"},"wed":{"close":"14:00","open":"07:00"}}'::jsonb, array['roaster']::text[], null, null, 'yellowlightdetroit.com listing, Wanderlog, ezCater, restaurantji', '2026-11-18', true),
    ('fc13c154-4b35-4255-b657-e1d976c1acd6', 'Cafe Sous Terre', '445 W Forest Ave, Detroit, MI 48201', 'Midtown', 42.35325, -83.06616, 'independent', '{"fri":{"close":"23:00","open":"08:00"},"mon":{"close":"17:00","open":"08:00"},"sat":{"close":"23:00","open":"08:00"},"sun":{"close":"23:00","open":"08:00"},"thu":{"close":"23:00","open":"08:00"},"tue":{"close":"17:00","open":"08:00"},"wed":{"close":"23:00","open":"08:00"}}'::jsonb, '{}'::text[], null, null, 'Shop website cafesousterre.com/faq, Wanderlog, restaurantji', '2026-11-18', true),
    ('3d1c6c89-5376-4334-9ad1-19684f58d2a2', 'Germack Roasting Co.', '2517 Russell St, Detroit, MI 48207', 'Eastern Market', 42.34616, -83.04047, 'independent', '{"fri":{"close":"15:00","open":"08:00"},"mon":{"close":"15:00","open":"08:00"},"sat":{"close":"15:00","open":"08:00"},"sun":null,"thu":{"close":"15:00","open":"08:00"},"tue":{"close":"15:00","open":"08:00"},"wed":{"close":"15:00","open":"08:00"}}'::jsonb, array['roaster']::text[], null, null, 'restaurantji (updated Nov 13, 2026), Eastern Market Instagram (Sept 2026)', '2026-11-18', true)
on conflict (id) do update set
    name = excluded.name,
    address = excluded.address,
    neighborhood = excluded.neighborhood,
    latitude = excluded.latitude,
    longitude = excluded.longitude,
    kind = excluded.kind,
    hours = excluded.hours,
    tags = excluded.tags,
    photo_url = excluded.photo_url,
    photo_rights = excluded.photo_rights,
    source = excluded.source,
    last_verified_date = excluded.last_verified_date,
    is_published = excluded.is_published,
    updated_at = now();

-- Verification (Sprint 0 definition of done): expect 10 published rows.
select count(*) as published_shops from public.shops where is_published = true;
