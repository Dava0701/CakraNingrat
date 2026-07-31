-- Jalankan di Supabase SQL Editor bila database sudah dibuat sebelumnya.
-- Aman dijalankan ulang: hanya mengisi bila tabel packages masih kosong.
insert into public.packages (name, category, description, price, photo_url)
select v.name, v.category, v.description, v.price, v.photo_url
from (values
  ('Paket Akad Intimate', 'Wedding', 'Pendampingan akad yang hangat, rapi, dan penuh makna untuk perayaan keluarga terdekat.', 8500000, 'assets/img/hero-wedding.jpg'),
  ('Paket Resepsi Jawa', 'Wedding', 'Rangkaian resepsi adat Jawa elegan dengan koordinasi menyeluruh dari awal hingga akhir acara.', 18500000, 'assets/img/portfolio-ceremony.jpg'),
  ('Paket Wedding Celebration', 'Wedding', 'Paket pernikahan lengkap dengan tata acara, koordinasi vendor, dan pengalaman tamu yang berkesan.', 27500000, 'assets/img/portfolio-reception.jpg'),
  ('Paket Special Event', 'Event', 'Perencanaan dan pelaksanaan event profesional untuk momen personal maupun korporat.', 12000000, 'assets/img/portfolio-event.jpg')
) as v(name, category, description, price, photo_url)
where not exists (select 1 from public.packages);
