-- Oturum 4 ödevi: Ocak backfill ve Şubat API yüklemesi.
-- Adım 1: İki klasördeki API yanıtlarını tipli görünüme al.
CREATE OR REPLACE VIEW trafik_api AS
SELECT
    r.DATE_TIME::TIMESTAMP AS DATE_TIME,
    r.GEOHASH,
    r.LATITUDE::DOUBLE AS LATITUDE,
    r.LONGITUDE::DOUBLE AS LONGITUDE,
    r.MINIMUM_SPEED::BIGINT AS MINIMUM_SPEED,
    r.MAXIMUM_SPEED::BIGINT AS MAXIMUM_SPEED,
    r.AVERAGE_SPEED::BIGINT AS AVERAGE_SPEED,
    r.NUMBER_OF_VEHICLES::BIGINT AS NUMBER_OF_VEHICLES,
    parse_filename(filename) AS _kaynak_dosya,
    strptime(left(parse_filename(filename), 16), '%Y-%m-%dT%H-%M') AS _cekim_zamani
FROM (
    SELECT unnest(result.records) AS r, filename
    FROM read_json([
        'veri/api/trafik_1_subat/*.json',
        'veri/api/trafik_2_subat/*.json'
    ], filename = true)
);

-- Adım 2: Silver tabloyu ilk yüklemede oluştur.
CREATE TABLE IF NOT EXISTS lake.silver.trafik (
    DATE_TIME TIMESTAMP,
    GEOHASH VARCHAR,
    LATITUDE DOUBLE,
    LONGITUDE DOUBLE,
    MINIMUM_SPEED BIGINT,
    MAXIMUM_SPEED BIGINT,
    AVERAGE_SPEED BIGINT,
    NUMBER_OF_VEHICLES BIGINT,
    _kaynak_dosya VARCHAR,
    _cekim_zamani TIMESTAMP
)
PARTITIONED BY (month(DATE_TIME));

-- Adım 3: Yalnızca Ocak dosyasını bronze tablodan yükle.
MERGE INTO lake.silver.trafik AS hedef
USING (
    SELECT * EXCLUDE (_yukleme_zamani), _yukleme_zamani::TIMESTAMP AS _cekim_zamani
    FROM lake.bronze.trafik
    WHERE _kaynak_dosya = 'trafik_2024_01.csv.gz'
    QUALIFY row_number() OVER (
        PARTITION BY DATE_TIME, GEOHASH ORDER BY _yukleme_zamani DESC
    ) = 1
) AS kaynak
ON hedef.DATE_TIME = kaynak.DATE_TIME AND hedef.GEOHASH = kaynak.GEOHASH
WHEN MATCHED AND kaynak._cekim_zamani > hedef._cekim_zamani THEN UPDATE BY NAME
WHEN NOT MATCHED THEN INSERT BY NAME;

-- Adım 4: Her API ölçümünün en yeni çekimini yükle.
MERGE INTO lake.silver.trafik AS hedef
USING (
    SELECT *
    FROM trafik_api
    QUALIFY row_number() OVER (
        PARTITION BY DATE_TIME, GEOHASH ORDER BY _cekim_zamani DESC, _kaynak_dosya
    ) = 1
) AS kaynak
ON hedef.DATE_TIME = kaynak.DATE_TIME AND hedef.GEOHASH = kaynak.GEOHASH
WHEN MATCHED AND kaynak._cekim_zamani > hedef._cekim_zamani THEN UPDATE BY NAME
WHEN NOT MATCHED THEN INSERT BY NAME;

-- Adım 5: Dönem toplamlarını ve snapshot sayısını göster.
SELECT
    CASE WHEN DATE_TIME < DATE '2024-02-01' THEN 'Ocak'
         ELSE day(DATE_TIME) || ' Şubat' END AS donem,
    count(*) AS satir,
    sum(NUMBER_OF_VEHICLES) AS arac
FROM lake.silver.trafik
GROUP BY donem
ORDER BY min(DATE_TIME);

SELECT count(*) AS snapshot_sayisi
FROM iceberg_snapshots('lake.silver.trafik');

-- İleri görev: 2 Şubat'ın ilk çekimindeki tekrarları bul.
SELECT DATE_TIME, GEOHASH, _cekim_zamani, count(*) AS tekrar_sayisi
FROM trafik_api
WHERE DATE_TIME >= DATE '2024-02-02'
  AND DATE_TIME < DATE '2024-02-03'
  AND _cekim_zamani = TIMESTAMP '2024-02-03 01:10:00'
GROUP BY DATE_TIME, GEOHASH, _cekim_zamani
HAVING count(*) > 1
ORDER BY DATE_TIME, GEOHASH;

SELECT DATE_TIME, GEOHASH, _cekim_zamani,
       list(_kaynak_dosya ORDER BY _kaynak_dosya) AS kaynak_dosyalar
FROM trafik_api
WHERE DATE_TIME >= DATE '2024-02-02'
  AND DATE_TIME < DATE '2024-02-03'
  AND _cekim_zamani = TIMESTAMP '2024-02-03 01:10:00'
GROUP BY DATE_TIME, GEOHASH, _cekim_zamani
HAVING count(*) > 1
ORDER BY DATE_TIME, GEOHASH;
