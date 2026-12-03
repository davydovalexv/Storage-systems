-- Описание
-- Ключи Data Vault 2.0
--   Хаб:    hash key = MD5(бизнес-ключ), уникальный бизнес-ключ, load_date, record_source.
--   Линк:   hash key = MD5(бизнес-ключи участников в фиксированном порядке).
--   Сателлит: (hash key родителя, load_date), плюс hashdiff описательных полей.
-- Хеш — 32 шестнадцатеричных символа в нижнем регистре:
--   lower(to_hex(md5(to_utf8(concat(cast(k1 AS varchar), '||', cast(k2 AS varchar), ...)))))
-- load_date — техническое время загрузки, одно на весь прогон.
-- record_source — 'tpch.tiny'.
--
-- Хабы
--   hub_region    regionkey
--   hub_nation    nationkey
--   hub_supplier  suppkey
--   hub_customer  custkey
--   hub_part      partkey
--   hub_order     orderkey
--
-- Линки
--   link_nation_region     nation -> region          (из nation.regionkey)
--   link_supplier_nation   supplier -> nation
--   link_customer_nation   customer -> nation
--   link_order_customer    order -> customer
--   link_part_supplier     part <-> supplier         (зерно partsupp)
--   link_lineitem          order + part + supplier + linenumber
--
-- Сателлиты и куда попали колонки источника
--   sat_region         name, comment
--   sat_nation         name, comment                         (regionkey — в линке)
--   sat_supplier       name, address, phone, acctbal, comment (nationkey — в линке)
--   sat_customer       name, address, phone, acctbal, mktsegment, comment
--   sat_part           name, mfgr, brand, type, size, container, retailprice, comment
--   sat_order          orderstatus, totalprice, orderdate, orderpriority, clerk,
--                      shippriority, comment                 (custkey — в линке)
--   sat_part_supplier  availqty, supplycost, comment         (на link_part_supplier)
--   sat_lineitem       quantity, extendedprice, discount, tax, returnflag, linestatus,
--                      shipdate, commitdate, receiptdate, shipinstruct, shipmode, comment
--
-- Деньги и количества хранятся как numeric(15,2)
--
-- Загрузка
--   Схема stg — полная копия tpch.tiny в PostgreSQL.
--   Параметр дня лежит в dds.load_params.business_date:
--     NULL            — полная загрузка всех сущностей tiny;
--     конкретная дата — заказы с orderdate = эта дата, их строки и только те
--                       клиенты, детали, поставщики, поставки, страны и регионы,
--                       которые в этих заказах участвуют.
--   Хаб и линк вставляются, только если такого hash key ещё нет.
--   Сателлит вставляется, только если записи ещё не было или hashdiff отличается
--   от последней версии. Повторный прогон те же данные не дублирует.
--   Загрузка за день — тот же код. Меняется строка параметра, заново строится
--   дельта, затем выполняются те же INSERT.
--
-- Часть 1. Схема и таблицы в PostgreSQL (база tpch).

DROP SCHEMA IF EXISTS dds CASCADE;
DROP SCHEMA IF EXISTS stg CASCADE;

CREATE SCHEMA stg;
CREATE SCHEMA dds;

COMMENT ON SCHEMA stg IS 'Полная копия источника tpch.tiny.';
COMMENT ON SCHEMA dds IS 'Слой DDS, модель Data Vault по TPC-H.';

-- Staging. Имена и типы колонок совпадают с tpch.tiny, чтобы перенос был прямым.

CREATE TABLE stg.region (
    regionkey bigint       NOT NULL,
    name      varchar(25)  NOT NULL,
    comment   varchar(152) NOT NULL,
    CONSTRAINT stg_region_pk PRIMARY KEY (regionkey)
);

CREATE TABLE stg.nation (
    nationkey bigint       NOT NULL,
    name      varchar(25)  NOT NULL,
    regionkey bigint       NOT NULL,
    comment   varchar(152) NOT NULL,
    CONSTRAINT stg_nation_pk PRIMARY KEY (nationkey),
    CONSTRAINT stg_nation_region_fk FOREIGN KEY (regionkey) REFERENCES stg.region (regionkey)
);

CREATE TABLE stg.supplier (
    suppkey   bigint       NOT NULL,
    name      varchar(25)  NOT NULL,
    address   varchar(40)  NOT NULL,
    nationkey bigint       NOT NULL,
    phone     varchar(15)  NOT NULL,
    acctbal   double precision NOT NULL,
    comment   varchar(101) NOT NULL,
    CONSTRAINT stg_supplier_pk PRIMARY KEY (suppkey),
    CONSTRAINT stg_supplier_nation_fk FOREIGN KEY (nationkey) REFERENCES stg.nation (nationkey)
);

CREATE TABLE stg.customer (
    custkey     bigint       NOT NULL,
    name        varchar(25)  NOT NULL,
    address     varchar(40)  NOT NULL,
    nationkey   bigint       NOT NULL,
    phone       varchar(15)  NOT NULL,
    acctbal     double precision NOT NULL,
    mktsegment  varchar(10)  NOT NULL,
    comment     varchar(117) NOT NULL,
    CONSTRAINT stg_customer_pk PRIMARY KEY (custkey),
    CONSTRAINT stg_customer_nation_fk FOREIGN KEY (nationkey) REFERENCES stg.nation (nationkey)
);

CREATE TABLE stg.part (
    partkey     bigint       NOT NULL,
    name        varchar(55)  NOT NULL,
    mfgr        varchar(25)  NOT NULL,
    brand       varchar(10)  NOT NULL,
    type        varchar(25)  NOT NULL,
    size        integer      NOT NULL,
    container   varchar(10)  NOT NULL,
    retailprice double precision NOT NULL,
    comment     varchar(23)  NOT NULL,
    CONSTRAINT stg_part_pk PRIMARY KEY (partkey)
);

CREATE TABLE stg.partsupp (
    partkey    bigint       NOT NULL,
    suppkey    bigint       NOT NULL,
    availqty   integer      NOT NULL,
    supplycost double precision NOT NULL,
    comment    varchar(199) NOT NULL,
    CONSTRAINT stg_partsupp_pk PRIMARY KEY (partkey, suppkey),
    CONSTRAINT stg_partsupp_part_fk FOREIGN KEY (partkey) REFERENCES stg.part (partkey),
    CONSTRAINT stg_partsupp_supplier_fk FOREIGN KEY (suppkey) REFERENCES stg.supplier (suppkey)
);

CREATE TABLE stg.orders (
    orderkey      bigint       NOT NULL,
    custkey       bigint       NOT NULL,
    orderstatus   varchar(1)   NOT NULL,
    totalprice    double precision NOT NULL,
    orderdate     date         NOT NULL,
    orderpriority varchar(15)  NOT NULL,
    clerk         varchar(15)  NOT NULL,
    shippriority  integer      NOT NULL,
    comment       varchar(79)  NOT NULL,
    CONSTRAINT stg_orders_pk PRIMARY KEY (orderkey),
    CONSTRAINT stg_orders_customer_fk FOREIGN KEY (custkey) REFERENCES stg.customer (custkey)
);

CREATE TABLE stg.lineitem (
    orderkey      bigint       NOT NULL,
    partkey       bigint       NOT NULL,
    suppkey       bigint       NOT NULL,
    linenumber    integer      NOT NULL,
    quantity      double precision NOT NULL,
    extendedprice double precision NOT NULL,
    discount      double precision NOT NULL,
    tax           double precision NOT NULL,
    returnflag    varchar(1)   NOT NULL,
    linestatus    varchar(1)   NOT NULL,
    shipdate      date         NOT NULL,
    commitdate    date         NOT NULL,
    receiptdate   date         NOT NULL,
    shipinstruct  varchar(25)  NOT NULL,
    shipmode      varchar(10)  NOT NULL,
    comment       varchar(44)  NOT NULL,
    CONSTRAINT stg_lineitem_pk PRIMARY KEY (orderkey, linenumber),
    CONSTRAINT stg_lineitem_order_fk FOREIGN KEY (orderkey) REFERENCES stg.orders (orderkey),
    CONSTRAINT stg_lineitem_part_fk FOREIGN KEY (partkey) REFERENCES stg.part (partkey),
    CONSTRAINT stg_lineitem_supplier_fk FOREIGN KEY (suppkey) REFERENCES stg.supplier (suppkey),
    CONSTRAINT stg_lineitem_partsupp_fk FOREIGN KEY (partkey, suppkey) REFERENCES stg.partsupp (partkey, suppkey)
);

-- Параметр загрузки. Одна строка: params_id всегда 1.
-- business_date IS NULL — полная загрузка, иначе заказы за этот день.

CREATE TABLE dds.load_params (
    params_id     integer PRIMARY KEY DEFAULT 1,
    business_date date,
    load_date     timestamp   NOT NULL,
    record_source varchar(50) NOT NULL,
    CONSTRAINT load_params_singleton CHECK (params_id = 1)
);

-- Хабы

CREATE TABLE dds.hub_region (
    hub_region_hk varchar(32)  NOT NULL,
    regionkey     bigint       NOT NULL,
    load_date     timestamp    NOT NULL,
    record_source varchar(50)  NOT NULL,
    CONSTRAINT hub_region_pk PRIMARY KEY (hub_region_hk),
    CONSTRAINT hub_region_bk UNIQUE (regionkey)
);

CREATE TABLE dds.hub_nation (
    hub_nation_hk varchar(32)  NOT NULL,
    nationkey     bigint       NOT NULL,
    load_date     timestamp    NOT NULL,
    record_source varchar(50)  NOT NULL,
    CONSTRAINT hub_nation_pk PRIMARY KEY (hub_nation_hk),
    CONSTRAINT hub_nation_bk UNIQUE (nationkey)
);

CREATE TABLE dds.hub_supplier (
    hub_supplier_hk varchar(32) NOT NULL,
    suppkey         bigint      NOT NULL,
    load_date       timestamp   NOT NULL,
    record_source   varchar(50) NOT NULL,
    CONSTRAINT hub_supplier_pk PRIMARY KEY (hub_supplier_hk),
    CONSTRAINT hub_supplier_bk UNIQUE (suppkey)
);

CREATE TABLE dds.hub_customer (
    hub_customer_hk varchar(32) NOT NULL,
    custkey         bigint      NOT NULL,
    load_date       timestamp   NOT NULL,
    record_source   varchar(50) NOT NULL,
    CONSTRAINT hub_customer_pk PRIMARY KEY (hub_customer_hk),
    CONSTRAINT hub_customer_bk UNIQUE (custkey)
);

CREATE TABLE dds.hub_part (
    hub_part_hk   varchar(32) NOT NULL,
    partkey       bigint      NOT NULL,
    load_date     timestamp   NOT NULL,
    record_source varchar(50) NOT NULL,
    CONSTRAINT hub_part_pk PRIMARY KEY (hub_part_hk),
    CONSTRAINT hub_part_bk UNIQUE (partkey)
);

CREATE TABLE dds.hub_order (
    hub_order_hk  varchar(32) NOT NULL,
    orderkey      bigint      NOT NULL,
    load_date     timestamp   NOT NULL,
    record_source varchar(50) NOT NULL,
    CONSTRAINT hub_order_pk PRIMARY KEY (hub_order_hk),
    CONSTRAINT hub_order_bk UNIQUE (orderkey)
);

-- Линки

CREATE TABLE dds.link_nation_region (
    link_nation_region_hk varchar(32) NOT NULL,
    hub_nation_hk         varchar(32) NOT NULL,
    hub_region_hk         varchar(32) NOT NULL,
    load_date             timestamp   NOT NULL,
    record_source         varchar(50) NOT NULL,
    CONSTRAINT link_nation_region_pk PRIMARY KEY (link_nation_region_hk),
    CONSTRAINT link_nation_region_nation_fk FOREIGN KEY (hub_nation_hk) REFERENCES dds.hub_nation (hub_nation_hk),
    CONSTRAINT link_nation_region_region_fk FOREIGN KEY (hub_region_hk) REFERENCES dds.hub_region (hub_region_hk)
);

CREATE TABLE dds.link_supplier_nation (
    link_supplier_nation_hk varchar(32) NOT NULL,
    hub_supplier_hk         varchar(32) NOT NULL,
    hub_nation_hk           varchar(32) NOT NULL,
    load_date               timestamp   NOT NULL,
    record_source           varchar(50) NOT NULL,
    CONSTRAINT link_supplier_nation_pk PRIMARY KEY (link_supplier_nation_hk),
    CONSTRAINT link_supplier_nation_supplier_fk FOREIGN KEY (hub_supplier_hk) REFERENCES dds.hub_supplier (hub_supplier_hk),
    CONSTRAINT link_supplier_nation_nation_fk FOREIGN KEY (hub_nation_hk) REFERENCES dds.hub_nation (hub_nation_hk)
);

CREATE TABLE dds.link_customer_nation (
    link_customer_nation_hk varchar(32) NOT NULL,
    hub_customer_hk         varchar(32) NOT NULL,
    hub_nation_hk           varchar(32) NOT NULL,
    load_date               timestamp   NOT NULL,
    record_source           varchar(50) NOT NULL,
    CONSTRAINT link_customer_nation_pk PRIMARY KEY (link_customer_nation_hk),
    CONSTRAINT link_customer_nation_customer_fk FOREIGN KEY (hub_customer_hk) REFERENCES dds.hub_customer (hub_customer_hk),
    CONSTRAINT link_customer_nation_nation_fk FOREIGN KEY (hub_nation_hk) REFERENCES dds.hub_nation (hub_nation_hk)
);

CREATE TABLE dds.link_order_customer (
    link_order_customer_hk varchar(32) NOT NULL,
    hub_order_hk           varchar(32) NOT NULL,
    hub_customer_hk        varchar(32) NOT NULL,
    load_date              timestamp   NOT NULL,
    record_source          varchar(50) NOT NULL,
    CONSTRAINT link_order_customer_pk PRIMARY KEY (link_order_customer_hk),
    CONSTRAINT link_order_customer_order_fk FOREIGN KEY (hub_order_hk) REFERENCES dds.hub_order (hub_order_hk),
    CONSTRAINT link_order_customer_customer_fk FOREIGN KEY (hub_customer_hk) REFERENCES dds.hub_customer (hub_customer_hk)
);

CREATE TABLE dds.link_part_supplier (
    link_part_supplier_hk varchar(32) NOT NULL,
    hub_part_hk           varchar(32) NOT NULL,
    hub_supplier_hk       varchar(32) NOT NULL,
    load_date             timestamp   NOT NULL,
    record_source         varchar(50) NOT NULL,
    CONSTRAINT link_part_supplier_pk PRIMARY KEY (link_part_supplier_hk),
    CONSTRAINT link_part_supplier_part_fk FOREIGN KEY (hub_part_hk) REFERENCES dds.hub_part (hub_part_hk),
    CONSTRAINT link_part_supplier_supplier_fk FOREIGN KEY (hub_supplier_hk) REFERENCES dds.hub_supplier (hub_supplier_hk)
);

CREATE TABLE dds.link_lineitem (
    link_lineitem_hk varchar(32) NOT NULL,
    hub_order_hk     varchar(32) NOT NULL,
    hub_part_hk      varchar(32) NOT NULL,
    hub_supplier_hk  varchar(32) NOT NULL,
    linenumber       integer     NOT NULL,
    load_date        timestamp   NOT NULL,
    record_source    varchar(50) NOT NULL,
    CONSTRAINT link_lineitem_pk PRIMARY KEY (link_lineitem_hk),
    CONSTRAINT link_lineitem_order_fk FOREIGN KEY (hub_order_hk) REFERENCES dds.hub_order (hub_order_hk),
    CONSTRAINT link_lineitem_part_fk FOREIGN KEY (hub_part_hk) REFERENCES dds.hub_part (hub_part_hk),
    CONSTRAINT link_lineitem_supplier_fk FOREIGN KEY (hub_supplier_hk) REFERENCES dds.hub_supplier (hub_supplier_hk)
);

-- Сателлиты

CREATE TABLE dds.sat_region (
    hub_region_hk varchar(32)  NOT NULL,
    load_date     timestamp    NOT NULL,
    hashdiff      varchar(32)  NOT NULL,
    record_source varchar(50)  NOT NULL,
    name          varchar(25)  NOT NULL,
    comment       varchar(152) NOT NULL,
    CONSTRAINT sat_region_pk PRIMARY KEY (hub_region_hk, load_date),
    CONSTRAINT sat_region_hub_fk FOREIGN KEY (hub_region_hk) REFERENCES dds.hub_region (hub_region_hk)
);

CREATE TABLE dds.sat_nation (
    hub_nation_hk varchar(32)  NOT NULL,
    load_date     timestamp    NOT NULL,
    hashdiff      varchar(32)  NOT NULL,
    record_source varchar(50)  NOT NULL,
    name          varchar(25)  NOT NULL,
    comment       varchar(152) NOT NULL,
    CONSTRAINT sat_nation_pk PRIMARY KEY (hub_nation_hk, load_date),
    CONSTRAINT sat_nation_hub_fk FOREIGN KEY (hub_nation_hk) REFERENCES dds.hub_nation (hub_nation_hk)
);

CREATE TABLE dds.sat_supplier (
    hub_supplier_hk varchar(32)  NOT NULL,
    load_date       timestamp    NOT NULL,
    hashdiff        varchar(32)  NOT NULL,
    record_source   varchar(50)  NOT NULL,
    name            varchar(25)  NOT NULL,
    address         varchar(40)  NOT NULL,
    phone           varchar(15)  NOT NULL,
    acctbal         numeric(15, 2) NOT NULL,
    comment         varchar(101) NOT NULL,
    CONSTRAINT sat_supplier_pk PRIMARY KEY (hub_supplier_hk, load_date),
    CONSTRAINT sat_supplier_hub_fk FOREIGN KEY (hub_supplier_hk) REFERENCES dds.hub_supplier (hub_supplier_hk)
);

CREATE TABLE dds.sat_customer (
    hub_customer_hk varchar(32)  NOT NULL,
    load_date       timestamp    NOT NULL,
    hashdiff        varchar(32)  NOT NULL,
    record_source   varchar(50)  NOT NULL,
    name            varchar(25)  NOT NULL,
    address         varchar(40)  NOT NULL,
    phone           varchar(15)  NOT NULL,
    acctbal         numeric(15, 2) NOT NULL,
    mktsegment      varchar(10)  NOT NULL,
    comment         varchar(117) NOT NULL,
    CONSTRAINT sat_customer_pk PRIMARY KEY (hub_customer_hk, load_date),
    CONSTRAINT sat_customer_hub_fk FOREIGN KEY (hub_customer_hk) REFERENCES dds.hub_customer (hub_customer_hk)
);

CREATE TABLE dds.sat_part (
    hub_part_hk   varchar(32)  NOT NULL,
    load_date     timestamp    NOT NULL,
    hashdiff      varchar(32)  NOT NULL,
    record_source varchar(50)  NOT NULL,
    name          varchar(55)  NOT NULL,
    mfgr          varchar(25)  NOT NULL,
    brand         varchar(10)  NOT NULL,
    type          varchar(25)  NOT NULL,
    size          integer      NOT NULL,
    container     varchar(10)  NOT NULL,
    retailprice   numeric(15, 2) NOT NULL,
    comment       varchar(23)  NOT NULL,
    CONSTRAINT sat_part_pk PRIMARY KEY (hub_part_hk, load_date),
    CONSTRAINT sat_part_hub_fk FOREIGN KEY (hub_part_hk) REFERENCES dds.hub_part (hub_part_hk)
);

CREATE TABLE dds.sat_order (
    hub_order_hk  varchar(32)  NOT NULL,
    load_date     timestamp    NOT NULL,
    hashdiff      varchar(32)  NOT NULL,
    record_source varchar(50)  NOT NULL,
    orderstatus   varchar(1)   NOT NULL,
    totalprice    numeric(15, 2) NOT NULL,
    orderdate     date         NOT NULL,
    orderpriority varchar(15)  NOT NULL,
    clerk         varchar(15)  NOT NULL,
    shippriority  integer      NOT NULL,
    comment       varchar(79)  NOT NULL,
    CONSTRAINT sat_order_pk PRIMARY KEY (hub_order_hk, load_date),
    CONSTRAINT sat_order_hub_fk FOREIGN KEY (hub_order_hk) REFERENCES dds.hub_order (hub_order_hk)
);

CREATE TABLE dds.sat_part_supplier (
    link_part_supplier_hk varchar(32) NOT NULL,
    load_date             timestamp   NOT NULL,
    hashdiff              varchar(32) NOT NULL,
    record_source         varchar(50) NOT NULL,
    availqty              integer     NOT NULL,
    supplycost            numeric(15, 2) NOT NULL,
    comment               varchar(199) NOT NULL,
    CONSTRAINT sat_part_supplier_pk PRIMARY KEY (link_part_supplier_hk, load_date),
    CONSTRAINT sat_part_supplier_link_fk FOREIGN KEY (link_part_supplier_hk) REFERENCES dds.link_part_supplier (link_part_supplier_hk)
);

CREATE TABLE dds.sat_lineitem (
    link_lineitem_hk varchar(32) NOT NULL,
    load_date        timestamp   NOT NULL,
    hashdiff         varchar(32) NOT NULL,
    record_source    varchar(50) NOT NULL,
    quantity         numeric(15, 2) NOT NULL,
    extendedprice    numeric(15, 2) NOT NULL,
    discount         numeric(15, 2) NOT NULL,
    tax              numeric(15, 2) NOT NULL,
    returnflag       varchar(1)  NOT NULL,
    linestatus       varchar(1)  NOT NULL,
    shipdate         date        NOT NULL,
    commitdate       date        NOT NULL,
    receiptdate      date        NOT NULL,
    shipinstruct     varchar(25) NOT NULL,
    shipmode         varchar(10) NOT NULL,
    comment          varchar(44) NOT NULL,
    CONSTRAINT sat_lineitem_pk PRIMARY KEY (link_lineitem_hk, load_date),
    CONSTRAINT sat_lineitem_link_fk FOREIGN KEY (link_lineitem_hk) REFERENCES dds.link_lineitem (link_lineitem_hk)
);

-- Актуальная версия сателлита — строка с максимальным load_date.
CREATE VIEW dds.v_order_current AS
SELECT
    ho.orderkey,
    so.orderstatus,
    so.totalprice,
    so.orderdate,
    so.orderpriority,
    so.clerk,
    so.shippriority,
    hc.custkey,
    sc.name AS customer_name,
    sc.mktsegment
FROM dds.hub_order ho
JOIN (
    SELECT DISTINCT ON (hub_order_hk) *
    FROM dds.sat_order
    ORDER BY hub_order_hk, load_date DESC
) so ON so.hub_order_hk = ho.hub_order_hk
JOIN (
    SELECT DISTINCT ON (hub_order_hk) *
    FROM dds.link_order_customer
    ORDER BY hub_order_hk, load_date DESC
) loc ON loc.hub_order_hk = ho.hub_order_hk
JOIN dds.hub_customer hc
    ON hc.hub_customer_hk = loc.hub_customer_hk
JOIN (
    SELECT DISTINCT ON (hub_customer_hk) *
    FROM dds.sat_customer
    ORDER BY hub_customer_hk, load_date DESC
) sc ON sc.hub_customer_hk = hc.hub_customer_hk;

-- %%TRINO%%
-- Перенос tiny в PostgreSQL и загрузка DDS.

-- 3. Перегрузка tpch.tiny в PostgreSQL, схема stg.

DELETE FROM postgresql.stg.lineitem;
DELETE FROM postgresql.stg.orders;
DELETE FROM postgresql.stg.partsupp;
DELETE FROM postgresql.stg.customer;
DELETE FROM postgresql.stg.supplier;
DELETE FROM postgresql.stg.part;
DELETE FROM postgresql.stg.nation;
DELETE FROM postgresql.stg.region;

INSERT INTO postgresql.stg.region (regionkey, name, comment)
SELECT regionkey, name, comment FROM tpch.tiny.region;

INSERT INTO postgresql.stg.nation (nationkey, name, regionkey, comment)
SELECT nationkey, name, regionkey, comment FROM tpch.tiny.nation;

INSERT INTO postgresql.stg.supplier (suppkey, name, address, nationkey, phone, acctbal, comment)
SELECT suppkey, name, address, nationkey, phone, acctbal, comment FROM tpch.tiny.supplier;

INSERT INTO postgresql.stg.customer (custkey, name, address, nationkey, phone, acctbal, mktsegment, comment)
SELECT custkey, name, address, nationkey, phone, acctbal, mktsegment, comment FROM tpch.tiny.customer;

INSERT INTO postgresql.stg.part (partkey, name, mfgr, brand, type, size, container, retailprice, comment)
SELECT partkey, name, mfgr, brand, type, size, container, retailprice, comment FROM tpch.tiny.part;

INSERT INTO postgresql.stg.partsupp (partkey, suppkey, availqty, supplycost, comment)
SELECT partkey, suppkey, availqty, supplycost, comment FROM tpch.tiny.partsupp;

INSERT INTO postgresql.stg.orders (
    orderkey, custkey, orderstatus, totalprice, orderdate, orderpriority, clerk, shippriority, comment
)
SELECT
    orderkey, custkey, orderstatus, totalprice, orderdate, orderpriority, clerk, shippriority, comment
FROM tpch.tiny.orders;

INSERT INTO postgresql.stg.lineitem (
    orderkey, partkey, suppkey, linenumber, quantity, extendedprice, discount, tax,
    returnflag, linestatus, shipdate, commitdate, receiptdate, shipinstruct, shipmode, comment
)
SELECT
    orderkey, partkey, suppkey, linenumber, quantity, extendedprice, discount, tax,
    returnflag, linestatus, shipdate, commitdate, receiptdate, shipinstruct, shipmode, comment
FROM tpch.tiny.lineitem;

-- 4. Полная загрузка схемы tiny в DDS.
--    business_date = NULL означает «все даты».

DELETE FROM postgresql.dds.load_params;

INSERT INTO postgresql.dds.load_params (params_id, business_date, load_date, record_source)
VALUES (
    1,
    CAST(NULL AS date),
    CAST(current_timestamp AS timestamp(6)),
    'tpch.tiny'
);

-- Дельта прогона. При business_date IS NULL сюда попадает весь tiny.
-- Иначе — заказы этого дня и сущности, которые в них участвуют.

DROP TABLE IF EXISTS postgresql.stg.delta_orders;
CREATE TABLE postgresql.stg.delta_orders AS
SELECT o.*
FROM tpch.tiny.orders o
CROSS JOIN postgresql.dds.load_params p
WHERE p.business_date IS NULL
   OR o.orderdate = p.business_date;

DROP TABLE IF EXISTS postgresql.stg.delta_lineitem;
CREATE TABLE postgresql.stg.delta_lineitem AS
SELECT l.*
FROM tpch.tiny.lineitem l
WHERE l.orderkey IN (SELECT o.orderkey FROM postgresql.stg.delta_orders o);

DROP TABLE IF EXISTS postgresql.stg.delta_customer;
CREATE TABLE postgresql.stg.delta_customer AS
SELECT c.*
FROM tpch.tiny.customer c
CROSS JOIN postgresql.dds.load_params p
WHERE p.business_date IS NULL
   OR c.custkey IN (SELECT o.custkey FROM postgresql.stg.delta_orders o);

DROP TABLE IF EXISTS postgresql.stg.delta_part;
CREATE TABLE postgresql.stg.delta_part AS
SELECT pt.*
FROM tpch.tiny.part pt
CROSS JOIN postgresql.dds.load_params p
WHERE p.business_date IS NULL
   OR pt.partkey IN (SELECT l.partkey FROM postgresql.stg.delta_lineitem l);

DROP TABLE IF EXISTS postgresql.stg.delta_supplier;
CREATE TABLE postgresql.stg.delta_supplier AS
SELECT s.*
FROM tpch.tiny.supplier s
CROSS JOIN postgresql.dds.load_params p
WHERE p.business_date IS NULL
   OR s.suppkey IN (SELECT l.suppkey FROM postgresql.stg.delta_lineitem l);

DROP TABLE IF EXISTS postgresql.stg.delta_partsupp;
CREATE TABLE postgresql.stg.delta_partsupp AS
SELECT ps.*
FROM tpch.tiny.partsupp ps
CROSS JOIN postgresql.dds.load_params p
WHERE p.business_date IS NULL
   OR EXISTS (
        SELECT 1
        FROM postgresql.stg.delta_lineitem l
        WHERE l.partkey = ps.partkey
          AND l.suppkey = ps.suppkey
   );

DROP TABLE IF EXISTS postgresql.stg.delta_nation;
CREATE TABLE postgresql.stg.delta_nation AS
SELECT n.*
FROM tpch.tiny.nation n
CROSS JOIN postgresql.dds.load_params p
WHERE p.business_date IS NULL
   OR n.nationkey IN (SELECT c.nationkey FROM postgresql.stg.delta_customer c)
   OR n.nationkey IN (SELECT s.nationkey FROM postgresql.stg.delta_supplier s);

DROP TABLE IF EXISTS postgresql.stg.delta_region;
CREATE TABLE postgresql.stg.delta_region AS
SELECT r.*
FROM tpch.tiny.region r
CROSS JOIN postgresql.dds.load_params p
WHERE p.business_date IS NULL
   OR r.regionkey IN (SELECT n.regionkey FROM postgresql.stg.delta_nation n);

-- Хабы. Повторная загрузка не создаёт вторую строку того же бизнес-ключа.

INSERT INTO postgresql.dds.hub_region (hub_region_hk, regionkey, load_date, record_source)
SELECT s.hub_region_hk, s.regionkey, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.regionkey AS varchar))))) AS hub_region_hk,
        d.regionkey,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_region d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.hub_region h
    ON h.hub_region_hk = s.hub_region_hk
WHERE h.hub_region_hk IS NULL;

INSERT INTO postgresql.dds.hub_nation (hub_nation_hk, nationkey, load_date, record_source)
SELECT s.hub_nation_hk, s.nationkey, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.nationkey AS varchar))))) AS hub_nation_hk,
        d.nationkey,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_nation d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.hub_nation h
    ON h.hub_nation_hk = s.hub_nation_hk
WHERE h.hub_nation_hk IS NULL;

INSERT INTO postgresql.dds.hub_supplier (hub_supplier_hk, suppkey, load_date, record_source)
SELECT s.hub_supplier_hk, s.suppkey, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.suppkey AS varchar))))) AS hub_supplier_hk,
        d.suppkey,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_supplier d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.hub_supplier h
    ON h.hub_supplier_hk = s.hub_supplier_hk
WHERE h.hub_supplier_hk IS NULL;

INSERT INTO postgresql.dds.hub_customer (hub_customer_hk, custkey, load_date, record_source)
SELECT s.hub_customer_hk, s.custkey, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.custkey AS varchar))))) AS hub_customer_hk,
        d.custkey,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_customer d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.hub_customer h
    ON h.hub_customer_hk = s.hub_customer_hk
WHERE h.hub_customer_hk IS NULL;

INSERT INTO postgresql.dds.hub_part (hub_part_hk, partkey, load_date, record_source)
SELECT s.hub_part_hk, s.partkey, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.partkey AS varchar))))) AS hub_part_hk,
        d.partkey,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_part d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.hub_part h
    ON h.hub_part_hk = s.hub_part_hk
WHERE h.hub_part_hk IS NULL;

INSERT INTO postgresql.dds.hub_order (hub_order_hk, orderkey, load_date, record_source)
SELECT s.hub_order_hk, s.orderkey, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.orderkey AS varchar))))) AS hub_order_hk,
        d.orderkey,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_orders d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.hub_order h
    ON h.hub_order_hk = s.hub_order_hk
WHERE h.hub_order_hk IS NULL;

-- Линки. Hash key считается по бизнес-ключам участников, в одном и том же порядке.

INSERT INTO postgresql.dds.link_nation_region (link_nation_region_hk, hub_nation_hk, hub_region_hk, load_date, record_source)
SELECT s.link_nation_region_hk, s.hub_nation_hk, s.hub_region_hk, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.nationkey AS varchar), '||', cast(d.regionkey AS varchar)))))) AS link_nation_region_hk,
        lower(to_hex(md5(to_utf8(cast(d.nationkey AS varchar))))) AS hub_nation_hk,
        lower(to_hex(md5(to_utf8(cast(d.regionkey AS varchar))))) AS hub_region_hk,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_nation d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.link_nation_region l
    ON l.link_nation_region_hk = s.link_nation_region_hk
WHERE l.link_nation_region_hk IS NULL;

INSERT INTO postgresql.dds.link_supplier_nation (link_supplier_nation_hk, hub_supplier_hk, hub_nation_hk, load_date, record_source)
SELECT s.link_supplier_nation_hk, s.hub_supplier_hk, s.hub_nation_hk, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.suppkey AS varchar), '||', cast(d.nationkey AS varchar)))))) AS link_supplier_nation_hk,
        lower(to_hex(md5(to_utf8(cast(d.suppkey AS varchar))))) AS hub_supplier_hk,
        lower(to_hex(md5(to_utf8(cast(d.nationkey AS varchar))))) AS hub_nation_hk,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_supplier d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.link_supplier_nation l
    ON l.link_supplier_nation_hk = s.link_supplier_nation_hk
WHERE l.link_supplier_nation_hk IS NULL;

INSERT INTO postgresql.dds.link_customer_nation (link_customer_nation_hk, hub_customer_hk, hub_nation_hk, load_date, record_source)
SELECT s.link_customer_nation_hk, s.hub_customer_hk, s.hub_nation_hk, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.custkey AS varchar), '||', cast(d.nationkey AS varchar)))))) AS link_customer_nation_hk,
        lower(to_hex(md5(to_utf8(cast(d.custkey AS varchar))))) AS hub_customer_hk,
        lower(to_hex(md5(to_utf8(cast(d.nationkey AS varchar))))) AS hub_nation_hk,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_customer d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.link_customer_nation l
    ON l.link_customer_nation_hk = s.link_customer_nation_hk
WHERE l.link_customer_nation_hk IS NULL;

INSERT INTO postgresql.dds.link_order_customer (link_order_customer_hk, hub_order_hk, hub_customer_hk, load_date, record_source)
SELECT s.link_order_customer_hk, s.hub_order_hk, s.hub_customer_hk, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.orderkey AS varchar), '||', cast(d.custkey AS varchar)))))) AS link_order_customer_hk,
        lower(to_hex(md5(to_utf8(cast(d.orderkey AS varchar))))) AS hub_order_hk,
        lower(to_hex(md5(to_utf8(cast(d.custkey AS varchar))))) AS hub_customer_hk,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_orders d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.link_order_customer l
    ON l.link_order_customer_hk = s.link_order_customer_hk
WHERE l.link_order_customer_hk IS NULL;

INSERT INTO postgresql.dds.link_part_supplier (link_part_supplier_hk, hub_part_hk, hub_supplier_hk, load_date, record_source)
SELECT s.link_part_supplier_hk, s.hub_part_hk, s.hub_supplier_hk, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.partkey AS varchar), '||', cast(d.suppkey AS varchar)))))) AS link_part_supplier_hk,
        lower(to_hex(md5(to_utf8(cast(d.partkey AS varchar))))) AS hub_part_hk,
        lower(to_hex(md5(to_utf8(cast(d.suppkey AS varchar))))) AS hub_supplier_hk,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_partsupp d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.link_part_supplier l
    ON l.link_part_supplier_hk = s.link_part_supplier_hk
WHERE l.link_part_supplier_hk IS NULL;

INSERT INTO postgresql.dds.link_lineitem (link_lineitem_hk, hub_order_hk, hub_part_hk, hub_supplier_hk, linenumber, load_date, record_source)
SELECT s.link_lineitem_hk, s.hub_order_hk, s.hub_part_hk, s.hub_supplier_hk, s.linenumber, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.orderkey AS varchar), '||', cast(d.partkey AS varchar), '||', cast(d.suppkey AS varchar), '||', cast(d.linenumber AS varchar)))))) AS link_lineitem_hk,
        lower(to_hex(md5(to_utf8(cast(d.orderkey AS varchar))))) AS hub_order_hk,
        lower(to_hex(md5(to_utf8(cast(d.partkey AS varchar))))) AS hub_part_hk,
        lower(to_hex(md5(to_utf8(cast(d.suppkey AS varchar))))) AS hub_supplier_hk,
        d.linenumber,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_lineitem d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.link_lineitem l
    ON l.link_lineitem_hk = s.link_lineitem_hk
WHERE l.link_lineitem_hk IS NULL;

-- Сателлиты. Новая строка пишется только при новом ключе или смене hashdiff.

INSERT INTO postgresql.dds.sat_region (hub_region_hk, load_date, hashdiff, record_source, name, comment)
SELECT s.hub_region_hk, s.load_date, s.hashdiff, s.record_source, s.name, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.regionkey AS varchar))))) AS hub_region_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(d.name AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        d.name AS name,
        d.comment AS comment
    FROM postgresql.stg.delta_region d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT hub_region_hk, hashdiff
    FROM (
        SELECT
            hub_region_hk,
            hashdiff,
            row_number() OVER (PARTITION BY hub_region_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_region
    ) ranked
    WHERE rn = 1
) cur
    ON cur.hub_region_hk = s.hub_region_hk
WHERE cur.hub_region_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

INSERT INTO postgresql.dds.sat_nation (hub_nation_hk, load_date, hashdiff, record_source, name, comment)
SELECT s.hub_nation_hk, s.load_date, s.hashdiff, s.record_source, s.name, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.nationkey AS varchar))))) AS hub_nation_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(d.name AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        d.name AS name,
        d.comment AS comment
    FROM postgresql.stg.delta_nation d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT hub_nation_hk, hashdiff
    FROM (
        SELECT
            hub_nation_hk,
            hashdiff,
            row_number() OVER (PARTITION BY hub_nation_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_nation
    ) ranked
    WHERE rn = 1
) cur
    ON cur.hub_nation_hk = s.hub_nation_hk
WHERE cur.hub_nation_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

INSERT INTO postgresql.dds.sat_supplier (hub_supplier_hk, load_date, hashdiff, record_source, name, address, phone, acctbal, comment)
SELECT s.hub_supplier_hk, s.load_date, s.hashdiff, s.record_source, s.name, s.address, s.phone, s.acctbal, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.suppkey AS varchar))))) AS hub_supplier_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(d.name AS varchar), '<NULL>'), '||', coalesce(cast(d.address AS varchar), '<NULL>'), '||', coalesce(cast(d.phone AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.acctbal AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        d.name AS name,
        d.address AS address,
        d.phone AS phone,
        CAST(d.acctbal AS decimal(15, 2)) AS acctbal,
        d.comment AS comment
    FROM postgresql.stg.delta_supplier d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT hub_supplier_hk, hashdiff
    FROM (
        SELECT
            hub_supplier_hk,
            hashdiff,
            row_number() OVER (PARTITION BY hub_supplier_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_supplier
    ) ranked
    WHERE rn = 1
) cur
    ON cur.hub_supplier_hk = s.hub_supplier_hk
WHERE cur.hub_supplier_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

INSERT INTO postgresql.dds.sat_customer (hub_customer_hk, load_date, hashdiff, record_source, name, address, phone, acctbal, mktsegment, comment)
SELECT s.hub_customer_hk, s.load_date, s.hashdiff, s.record_source, s.name, s.address, s.phone, s.acctbal, s.mktsegment, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.custkey AS varchar))))) AS hub_customer_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(d.name AS varchar), '<NULL>'), '||', coalesce(cast(d.address AS varchar), '<NULL>'), '||', coalesce(cast(d.phone AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.acctbal AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(d.mktsegment AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        d.name AS name,
        d.address AS address,
        d.phone AS phone,
        CAST(d.acctbal AS decimal(15, 2)) AS acctbal,
        d.mktsegment AS mktsegment,
        d.comment AS comment
    FROM postgresql.stg.delta_customer d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT hub_customer_hk, hashdiff
    FROM (
        SELECT
            hub_customer_hk,
            hashdiff,
            row_number() OVER (PARTITION BY hub_customer_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_customer
    ) ranked
    WHERE rn = 1
) cur
    ON cur.hub_customer_hk = s.hub_customer_hk
WHERE cur.hub_customer_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

INSERT INTO postgresql.dds.sat_part (hub_part_hk, load_date, hashdiff, record_source, name, mfgr, brand, type, size, container, retailprice, comment)
SELECT s.hub_part_hk, s.load_date, s.hashdiff, s.record_source, s.name, s.mfgr, s.brand, s.type, s.size, s.container, s.retailprice, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.partkey AS varchar))))) AS hub_part_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(d.name AS varchar), '<NULL>'), '||', coalesce(cast(d.mfgr AS varchar), '<NULL>'), '||', coalesce(cast(d.brand AS varchar), '<NULL>'), '||', coalesce(cast(d.type AS varchar), '<NULL>'), '||', coalesce(cast(d.size AS varchar), '<NULL>'), '||', coalesce(cast(d.container AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.retailprice AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        d.name AS name,
        d.mfgr AS mfgr,
        d.brand AS brand,
        d.type AS type,
        d.size AS size,
        d.container AS container,
        CAST(d.retailprice AS decimal(15, 2)) AS retailprice,
        d.comment AS comment
    FROM postgresql.stg.delta_part d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT hub_part_hk, hashdiff
    FROM (
        SELECT
            hub_part_hk,
            hashdiff,
            row_number() OVER (PARTITION BY hub_part_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_part
    ) ranked
    WHERE rn = 1
) cur
    ON cur.hub_part_hk = s.hub_part_hk
WHERE cur.hub_part_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

INSERT INTO postgresql.dds.sat_order (hub_order_hk, load_date, hashdiff, record_source, orderstatus, totalprice, orderdate, orderpriority, clerk, shippriority, comment)
SELECT s.hub_order_hk, s.load_date, s.hashdiff, s.record_source, s.orderstatus, s.totalprice, s.orderdate, s.orderpriority, s.clerk, s.shippriority, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.orderkey AS varchar))))) AS hub_order_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(d.orderstatus AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.totalprice AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(d.orderdate AS varchar), '<NULL>'), '||', coalesce(cast(d.orderpriority AS varchar), '<NULL>'), '||', coalesce(cast(d.clerk AS varchar), '<NULL>'), '||', coalesce(cast(d.shippriority AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        d.orderstatus AS orderstatus,
        CAST(d.totalprice AS decimal(15, 2)) AS totalprice,
        d.orderdate AS orderdate,
        d.orderpriority AS orderpriority,
        d.clerk AS clerk,
        d.shippriority AS shippriority,
        d.comment AS comment
    FROM postgresql.stg.delta_orders d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT hub_order_hk, hashdiff
    FROM (
        SELECT
            hub_order_hk,
            hashdiff,
            row_number() OVER (PARTITION BY hub_order_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_order
    ) ranked
    WHERE rn = 1
) cur
    ON cur.hub_order_hk = s.hub_order_hk
WHERE cur.hub_order_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

INSERT INTO postgresql.dds.sat_part_supplier (link_part_supplier_hk, load_date, hashdiff, record_source, availqty, supplycost, comment)
SELECT s.link_part_supplier_hk, s.load_date, s.hashdiff, s.record_source, s.availqty, s.supplycost, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.partkey AS varchar), '||', cast(d.suppkey AS varchar)))))) AS link_part_supplier_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(d.availqty AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.supplycost AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        d.availqty AS availqty,
        CAST(d.supplycost AS decimal(15, 2)) AS supplycost,
        d.comment AS comment
    FROM postgresql.stg.delta_partsupp d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT link_part_supplier_hk, hashdiff
    FROM (
        SELECT
            link_part_supplier_hk,
            hashdiff,
            row_number() OVER (PARTITION BY link_part_supplier_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_part_supplier
    ) ranked
    WHERE rn = 1
) cur
    ON cur.link_part_supplier_hk = s.link_part_supplier_hk
WHERE cur.link_part_supplier_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

INSERT INTO postgresql.dds.sat_lineitem (link_lineitem_hk, load_date, hashdiff, record_source, quantity, extendedprice, discount, tax, returnflag, linestatus, shipdate, commitdate, receiptdate, shipinstruct, shipmode, comment)
SELECT s.link_lineitem_hk, s.load_date, s.hashdiff, s.record_source, s.quantity, s.extendedprice, s.discount, s.tax, s.returnflag, s.linestatus, s.shipdate, s.commitdate, s.receiptdate, s.shipinstruct, s.shipmode, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.orderkey AS varchar), '||', cast(d.partkey AS varchar), '||', cast(d.suppkey AS varchar), '||', cast(d.linenumber AS varchar)))))) AS link_lineitem_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(CAST(d.quantity AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.extendedprice AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.discount AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.tax AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(d.returnflag AS varchar), '<NULL>'), '||', coalesce(cast(d.linestatus AS varchar), '<NULL>'), '||', coalesce(cast(d.shipdate AS varchar), '<NULL>'), '||', coalesce(cast(d.commitdate AS varchar), '<NULL>'), '||', coalesce(cast(d.receiptdate AS varchar), '<NULL>'), '||', coalesce(cast(d.shipinstruct AS varchar), '<NULL>'), '||', coalesce(cast(d.shipmode AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        CAST(d.quantity AS decimal(15, 2)) AS quantity,
        CAST(d.extendedprice AS decimal(15, 2)) AS extendedprice,
        CAST(d.discount AS decimal(15, 2)) AS discount,
        CAST(d.tax AS decimal(15, 2)) AS tax,
        d.returnflag AS returnflag,
        d.linestatus AS linestatus,
        d.shipdate AS shipdate,
        d.commitdate AS commitdate,
        d.receiptdate AS receiptdate,
        d.shipinstruct AS shipinstruct,
        d.shipmode AS shipmode,
        d.comment AS comment
    FROM postgresql.stg.delta_lineitem d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT link_lineitem_hk, hashdiff
    FROM (
        SELECT
            link_lineitem_hk,
            hashdiff,
            row_number() OVER (PARTITION BY link_lineitem_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_lineitem
    ) ranked
    WHERE rn = 1
) cur
    ON cur.link_lineitem_hk = s.link_lineitem_hk
WHERE cur.link_lineitem_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

-- Контроль полной загрузки: число ключей DDS совпадает с tiny.

SELECT 'region' AS entity,
       (SELECT count(*) FROM tpch.tiny.region) AS source_cnt,
       (SELECT count(*) FROM postgresql.dds.hub_region) AS hub_cnt
UNION ALL
SELECT 'nation',
       (SELECT count(*) FROM tpch.tiny.nation),
       (SELECT count(*) FROM postgresql.dds.hub_nation)
UNION ALL
SELECT 'supplier',
       (SELECT count(*) FROM tpch.tiny.supplier),
       (SELECT count(*) FROM postgresql.dds.hub_supplier)
UNION ALL
SELECT 'customer',
       (SELECT count(*) FROM tpch.tiny.customer),
       (SELECT count(*) FROM postgresql.dds.hub_customer)
UNION ALL
SELECT 'part',
       (SELECT count(*) FROM tpch.tiny.part),
       (SELECT count(*) FROM postgresql.dds.hub_part)
UNION ALL
SELECT 'order',
       (SELECT count(*) FROM tpch.tiny.orders),
       (SELECT count(*) FROM postgresql.dds.hub_order)
UNION ALL
SELECT 'partsupp',
       (SELECT count(*) FROM tpch.tiny.partsupp),
       (SELECT count(*) FROM postgresql.dds.link_part_supplier)
UNION ALL
SELECT 'lineitem',
       (SELECT count(*) FROM tpch.tiny.lineitem),
       (SELECT count(*) FROM postgresql.dds.link_lineitem);

-- 5. Загрузка за день.
--    Тот же код извлечения и те же INSERT, что в полной загрузке.
--    Отличие — значение параметра business_date.
--    Ниже день 1995-12-19: в tiny на эту дату больше всего заказов (16).
--    Чтобы загрузить другой день, замените дату и выполните этот раздел
--    ещё раз: параметр, дельта, затем INSERT хабов, линков и сателлитов.
--
--    Что попадает в прогон за день:
--      orders     — orderdate = business_date
--      lineitem   — строки этих заказов
--      customer   — клиенты этих заказов
--      part       — детали этих строк
--      supplier   — поставщики этих строк
--      partsupp   — поставки таких пар деталь-поставщик
--      nation     — страны этих клиентов и поставщиков
--      region     — регионы этих стран

DELETE FROM postgresql.dds.load_params;

INSERT INTO postgresql.dds.load_params (params_id, business_date, load_date, record_source)
VALUES (
    1,
    DATE '1995-12-19',
    CAST(current_timestamp AS timestamp(6)),
    'tpch.tiny'
);

-- Дельта прогона. При business_date IS NULL сюда попадает весь tiny.
-- Иначе — заказы этого дня и сущности, которые в них участвуют.

DROP TABLE IF EXISTS postgresql.stg.delta_orders;
CREATE TABLE postgresql.stg.delta_orders AS
SELECT o.*
FROM tpch.tiny.orders o
CROSS JOIN postgresql.dds.load_params p
WHERE p.business_date IS NULL
   OR o.orderdate = p.business_date;

DROP TABLE IF EXISTS postgresql.stg.delta_lineitem;
CREATE TABLE postgresql.stg.delta_lineitem AS
SELECT l.*
FROM tpch.tiny.lineitem l
WHERE l.orderkey IN (SELECT o.orderkey FROM postgresql.stg.delta_orders o);

DROP TABLE IF EXISTS postgresql.stg.delta_customer;
CREATE TABLE postgresql.stg.delta_customer AS
SELECT c.*
FROM tpch.tiny.customer c
CROSS JOIN postgresql.dds.load_params p
WHERE p.business_date IS NULL
   OR c.custkey IN (SELECT o.custkey FROM postgresql.stg.delta_orders o);

DROP TABLE IF EXISTS postgresql.stg.delta_part;
CREATE TABLE postgresql.stg.delta_part AS
SELECT pt.*
FROM tpch.tiny.part pt
CROSS JOIN postgresql.dds.load_params p
WHERE p.business_date IS NULL
   OR pt.partkey IN (SELECT l.partkey FROM postgresql.stg.delta_lineitem l);

DROP TABLE IF EXISTS postgresql.stg.delta_supplier;
CREATE TABLE postgresql.stg.delta_supplier AS
SELECT s.*
FROM tpch.tiny.supplier s
CROSS JOIN postgresql.dds.load_params p
WHERE p.business_date IS NULL
   OR s.suppkey IN (SELECT l.suppkey FROM postgresql.stg.delta_lineitem l);

DROP TABLE IF EXISTS postgresql.stg.delta_partsupp;
CREATE TABLE postgresql.stg.delta_partsupp AS
SELECT ps.*
FROM tpch.tiny.partsupp ps
CROSS JOIN postgresql.dds.load_params p
WHERE p.business_date IS NULL
   OR EXISTS (
        SELECT 1
        FROM postgresql.stg.delta_lineitem l
        WHERE l.partkey = ps.partkey
          AND l.suppkey = ps.suppkey
   );

DROP TABLE IF EXISTS postgresql.stg.delta_nation;
CREATE TABLE postgresql.stg.delta_nation AS
SELECT n.*
FROM tpch.tiny.nation n
CROSS JOIN postgresql.dds.load_params p
WHERE p.business_date IS NULL
   OR n.nationkey IN (SELECT c.nationkey FROM postgresql.stg.delta_customer c)
   OR n.nationkey IN (SELECT s.nationkey FROM postgresql.stg.delta_supplier s);

DROP TABLE IF EXISTS postgresql.stg.delta_region;
CREATE TABLE postgresql.stg.delta_region AS
SELECT r.*
FROM tpch.tiny.region r
CROSS JOIN postgresql.dds.load_params p
WHERE p.business_date IS NULL
   OR r.regionkey IN (SELECT n.regionkey FROM postgresql.stg.delta_nation n);

-- Хабы. Повторная загрузка не создаёт вторую строку того же бизнес-ключа.

INSERT INTO postgresql.dds.hub_region (hub_region_hk, regionkey, load_date, record_source)
SELECT s.hub_region_hk, s.regionkey, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.regionkey AS varchar))))) AS hub_region_hk,
        d.regionkey,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_region d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.hub_region h
    ON h.hub_region_hk = s.hub_region_hk
WHERE h.hub_region_hk IS NULL;

INSERT INTO postgresql.dds.hub_nation (hub_nation_hk, nationkey, load_date, record_source)
SELECT s.hub_nation_hk, s.nationkey, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.nationkey AS varchar))))) AS hub_nation_hk,
        d.nationkey,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_nation d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.hub_nation h
    ON h.hub_nation_hk = s.hub_nation_hk
WHERE h.hub_nation_hk IS NULL;

INSERT INTO postgresql.dds.hub_supplier (hub_supplier_hk, suppkey, load_date, record_source)
SELECT s.hub_supplier_hk, s.suppkey, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.suppkey AS varchar))))) AS hub_supplier_hk,
        d.suppkey,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_supplier d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.hub_supplier h
    ON h.hub_supplier_hk = s.hub_supplier_hk
WHERE h.hub_supplier_hk IS NULL;

INSERT INTO postgresql.dds.hub_customer (hub_customer_hk, custkey, load_date, record_source)
SELECT s.hub_customer_hk, s.custkey, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.custkey AS varchar))))) AS hub_customer_hk,
        d.custkey,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_customer d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.hub_customer h
    ON h.hub_customer_hk = s.hub_customer_hk
WHERE h.hub_customer_hk IS NULL;

INSERT INTO postgresql.dds.hub_part (hub_part_hk, partkey, load_date, record_source)
SELECT s.hub_part_hk, s.partkey, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.partkey AS varchar))))) AS hub_part_hk,
        d.partkey,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_part d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.hub_part h
    ON h.hub_part_hk = s.hub_part_hk
WHERE h.hub_part_hk IS NULL;

INSERT INTO postgresql.dds.hub_order (hub_order_hk, orderkey, load_date, record_source)
SELECT s.hub_order_hk, s.orderkey, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.orderkey AS varchar))))) AS hub_order_hk,
        d.orderkey,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_orders d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.hub_order h
    ON h.hub_order_hk = s.hub_order_hk
WHERE h.hub_order_hk IS NULL;

-- Линки. Hash key считается по бизнес-ключам участников, в одном и том же порядке.

INSERT INTO postgresql.dds.link_nation_region (link_nation_region_hk, hub_nation_hk, hub_region_hk, load_date, record_source)
SELECT s.link_nation_region_hk, s.hub_nation_hk, s.hub_region_hk, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.nationkey AS varchar), '||', cast(d.regionkey AS varchar)))))) AS link_nation_region_hk,
        lower(to_hex(md5(to_utf8(cast(d.nationkey AS varchar))))) AS hub_nation_hk,
        lower(to_hex(md5(to_utf8(cast(d.regionkey AS varchar))))) AS hub_region_hk,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_nation d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.link_nation_region l
    ON l.link_nation_region_hk = s.link_nation_region_hk
WHERE l.link_nation_region_hk IS NULL;

INSERT INTO postgresql.dds.link_supplier_nation (link_supplier_nation_hk, hub_supplier_hk, hub_nation_hk, load_date, record_source)
SELECT s.link_supplier_nation_hk, s.hub_supplier_hk, s.hub_nation_hk, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.suppkey AS varchar), '||', cast(d.nationkey AS varchar)))))) AS link_supplier_nation_hk,
        lower(to_hex(md5(to_utf8(cast(d.suppkey AS varchar))))) AS hub_supplier_hk,
        lower(to_hex(md5(to_utf8(cast(d.nationkey AS varchar))))) AS hub_nation_hk,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_supplier d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.link_supplier_nation l
    ON l.link_supplier_nation_hk = s.link_supplier_nation_hk
WHERE l.link_supplier_nation_hk IS NULL;

INSERT INTO postgresql.dds.link_customer_nation (link_customer_nation_hk, hub_customer_hk, hub_nation_hk, load_date, record_source)
SELECT s.link_customer_nation_hk, s.hub_customer_hk, s.hub_nation_hk, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.custkey AS varchar), '||', cast(d.nationkey AS varchar)))))) AS link_customer_nation_hk,
        lower(to_hex(md5(to_utf8(cast(d.custkey AS varchar))))) AS hub_customer_hk,
        lower(to_hex(md5(to_utf8(cast(d.nationkey AS varchar))))) AS hub_nation_hk,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_customer d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.link_customer_nation l
    ON l.link_customer_nation_hk = s.link_customer_nation_hk
WHERE l.link_customer_nation_hk IS NULL;

INSERT INTO postgresql.dds.link_order_customer (link_order_customer_hk, hub_order_hk, hub_customer_hk, load_date, record_source)
SELECT s.link_order_customer_hk, s.hub_order_hk, s.hub_customer_hk, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.orderkey AS varchar), '||', cast(d.custkey AS varchar)))))) AS link_order_customer_hk,
        lower(to_hex(md5(to_utf8(cast(d.orderkey AS varchar))))) AS hub_order_hk,
        lower(to_hex(md5(to_utf8(cast(d.custkey AS varchar))))) AS hub_customer_hk,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_orders d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.link_order_customer l
    ON l.link_order_customer_hk = s.link_order_customer_hk
WHERE l.link_order_customer_hk IS NULL;

INSERT INTO postgresql.dds.link_part_supplier (link_part_supplier_hk, hub_part_hk, hub_supplier_hk, load_date, record_source)
SELECT s.link_part_supplier_hk, s.hub_part_hk, s.hub_supplier_hk, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.partkey AS varchar), '||', cast(d.suppkey AS varchar)))))) AS link_part_supplier_hk,
        lower(to_hex(md5(to_utf8(cast(d.partkey AS varchar))))) AS hub_part_hk,
        lower(to_hex(md5(to_utf8(cast(d.suppkey AS varchar))))) AS hub_supplier_hk,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_partsupp d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.link_part_supplier l
    ON l.link_part_supplier_hk = s.link_part_supplier_hk
WHERE l.link_part_supplier_hk IS NULL;

INSERT INTO postgresql.dds.link_lineitem (link_lineitem_hk, hub_order_hk, hub_part_hk, hub_supplier_hk, linenumber, load_date, record_source)
SELECT s.link_lineitem_hk, s.hub_order_hk, s.hub_part_hk, s.hub_supplier_hk, s.linenumber, s.load_date, s.record_source
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.orderkey AS varchar), '||', cast(d.partkey AS varchar), '||', cast(d.suppkey AS varchar), '||', cast(d.linenumber AS varchar)))))) AS link_lineitem_hk,
        lower(to_hex(md5(to_utf8(cast(d.orderkey AS varchar))))) AS hub_order_hk,
        lower(to_hex(md5(to_utf8(cast(d.partkey AS varchar))))) AS hub_part_hk,
        lower(to_hex(md5(to_utf8(cast(d.suppkey AS varchar))))) AS hub_supplier_hk,
        d.linenumber,
        p.load_date,
        p.record_source
    FROM postgresql.stg.delta_lineitem d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN postgresql.dds.link_lineitem l
    ON l.link_lineitem_hk = s.link_lineitem_hk
WHERE l.link_lineitem_hk IS NULL;

-- Сателлиты. Новая строка пишется только при новом ключе или смене hashdiff.

INSERT INTO postgresql.dds.sat_region (hub_region_hk, load_date, hashdiff, record_source, name, comment)
SELECT s.hub_region_hk, s.load_date, s.hashdiff, s.record_source, s.name, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.regionkey AS varchar))))) AS hub_region_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(d.name AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        d.name AS name,
        d.comment AS comment
    FROM postgresql.stg.delta_region d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT hub_region_hk, hashdiff
    FROM (
        SELECT
            hub_region_hk,
            hashdiff,
            row_number() OVER (PARTITION BY hub_region_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_region
    ) ranked
    WHERE rn = 1
) cur
    ON cur.hub_region_hk = s.hub_region_hk
WHERE cur.hub_region_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

INSERT INTO postgresql.dds.sat_nation (hub_nation_hk, load_date, hashdiff, record_source, name, comment)
SELECT s.hub_nation_hk, s.load_date, s.hashdiff, s.record_source, s.name, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.nationkey AS varchar))))) AS hub_nation_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(d.name AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        d.name AS name,
        d.comment AS comment
    FROM postgresql.stg.delta_nation d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT hub_nation_hk, hashdiff
    FROM (
        SELECT
            hub_nation_hk,
            hashdiff,
            row_number() OVER (PARTITION BY hub_nation_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_nation
    ) ranked
    WHERE rn = 1
) cur
    ON cur.hub_nation_hk = s.hub_nation_hk
WHERE cur.hub_nation_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

INSERT INTO postgresql.dds.sat_supplier (hub_supplier_hk, load_date, hashdiff, record_source, name, address, phone, acctbal, comment)
SELECT s.hub_supplier_hk, s.load_date, s.hashdiff, s.record_source, s.name, s.address, s.phone, s.acctbal, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.suppkey AS varchar))))) AS hub_supplier_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(d.name AS varchar), '<NULL>'), '||', coalesce(cast(d.address AS varchar), '<NULL>'), '||', coalesce(cast(d.phone AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.acctbal AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        d.name AS name,
        d.address AS address,
        d.phone AS phone,
        CAST(d.acctbal AS decimal(15, 2)) AS acctbal,
        d.comment AS comment
    FROM postgresql.stg.delta_supplier d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT hub_supplier_hk, hashdiff
    FROM (
        SELECT
            hub_supplier_hk,
            hashdiff,
            row_number() OVER (PARTITION BY hub_supplier_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_supplier
    ) ranked
    WHERE rn = 1
) cur
    ON cur.hub_supplier_hk = s.hub_supplier_hk
WHERE cur.hub_supplier_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

INSERT INTO postgresql.dds.sat_customer (hub_customer_hk, load_date, hashdiff, record_source, name, address, phone, acctbal, mktsegment, comment)
SELECT s.hub_customer_hk, s.load_date, s.hashdiff, s.record_source, s.name, s.address, s.phone, s.acctbal, s.mktsegment, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.custkey AS varchar))))) AS hub_customer_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(d.name AS varchar), '<NULL>'), '||', coalesce(cast(d.address AS varchar), '<NULL>'), '||', coalesce(cast(d.phone AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.acctbal AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(d.mktsegment AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        d.name AS name,
        d.address AS address,
        d.phone AS phone,
        CAST(d.acctbal AS decimal(15, 2)) AS acctbal,
        d.mktsegment AS mktsegment,
        d.comment AS comment
    FROM postgresql.stg.delta_customer d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT hub_customer_hk, hashdiff
    FROM (
        SELECT
            hub_customer_hk,
            hashdiff,
            row_number() OVER (PARTITION BY hub_customer_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_customer
    ) ranked
    WHERE rn = 1
) cur
    ON cur.hub_customer_hk = s.hub_customer_hk
WHERE cur.hub_customer_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

INSERT INTO postgresql.dds.sat_part (hub_part_hk, load_date, hashdiff, record_source, name, mfgr, brand, type, size, container, retailprice, comment)
SELECT s.hub_part_hk, s.load_date, s.hashdiff, s.record_source, s.name, s.mfgr, s.brand, s.type, s.size, s.container, s.retailprice, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.partkey AS varchar))))) AS hub_part_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(d.name AS varchar), '<NULL>'), '||', coalesce(cast(d.mfgr AS varchar), '<NULL>'), '||', coalesce(cast(d.brand AS varchar), '<NULL>'), '||', coalesce(cast(d.type AS varchar), '<NULL>'), '||', coalesce(cast(d.size AS varchar), '<NULL>'), '||', coalesce(cast(d.container AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.retailprice AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        d.name AS name,
        d.mfgr AS mfgr,
        d.brand AS brand,
        d.type AS type,
        d.size AS size,
        d.container AS container,
        CAST(d.retailprice AS decimal(15, 2)) AS retailprice,
        d.comment AS comment
    FROM postgresql.stg.delta_part d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT hub_part_hk, hashdiff
    FROM (
        SELECT
            hub_part_hk,
            hashdiff,
            row_number() OVER (PARTITION BY hub_part_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_part
    ) ranked
    WHERE rn = 1
) cur
    ON cur.hub_part_hk = s.hub_part_hk
WHERE cur.hub_part_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

INSERT INTO postgresql.dds.sat_order (hub_order_hk, load_date, hashdiff, record_source, orderstatus, totalprice, orderdate, orderpriority, clerk, shippriority, comment)
SELECT s.hub_order_hk, s.load_date, s.hashdiff, s.record_source, s.orderstatus, s.totalprice, s.orderdate, s.orderpriority, s.clerk, s.shippriority, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(cast(d.orderkey AS varchar))))) AS hub_order_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(d.orderstatus AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.totalprice AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(d.orderdate AS varchar), '<NULL>'), '||', coalesce(cast(d.orderpriority AS varchar), '<NULL>'), '||', coalesce(cast(d.clerk AS varchar), '<NULL>'), '||', coalesce(cast(d.shippriority AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        d.orderstatus AS orderstatus,
        CAST(d.totalprice AS decimal(15, 2)) AS totalprice,
        d.orderdate AS orderdate,
        d.orderpriority AS orderpriority,
        d.clerk AS clerk,
        d.shippriority AS shippriority,
        d.comment AS comment
    FROM postgresql.stg.delta_orders d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT hub_order_hk, hashdiff
    FROM (
        SELECT
            hub_order_hk,
            hashdiff,
            row_number() OVER (PARTITION BY hub_order_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_order
    ) ranked
    WHERE rn = 1
) cur
    ON cur.hub_order_hk = s.hub_order_hk
WHERE cur.hub_order_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

INSERT INTO postgresql.dds.sat_part_supplier (link_part_supplier_hk, load_date, hashdiff, record_source, availqty, supplycost, comment)
SELECT s.link_part_supplier_hk, s.load_date, s.hashdiff, s.record_source, s.availqty, s.supplycost, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.partkey AS varchar), '||', cast(d.suppkey AS varchar)))))) AS link_part_supplier_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(d.availqty AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.supplycost AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        d.availqty AS availqty,
        CAST(d.supplycost AS decimal(15, 2)) AS supplycost,
        d.comment AS comment
    FROM postgresql.stg.delta_partsupp d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT link_part_supplier_hk, hashdiff
    FROM (
        SELECT
            link_part_supplier_hk,
            hashdiff,
            row_number() OVER (PARTITION BY link_part_supplier_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_part_supplier
    ) ranked
    WHERE rn = 1
) cur
    ON cur.link_part_supplier_hk = s.link_part_supplier_hk
WHERE cur.link_part_supplier_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

INSERT INTO postgresql.dds.sat_lineitem (link_lineitem_hk, load_date, hashdiff, record_source, quantity, extendedprice, discount, tax, returnflag, linestatus, shipdate, commitdate, receiptdate, shipinstruct, shipmode, comment)
SELECT s.link_lineitem_hk, s.load_date, s.hashdiff, s.record_source, s.quantity, s.extendedprice, s.discount, s.tax, s.returnflag, s.linestatus, s.shipdate, s.commitdate, s.receiptdate, s.shipinstruct, s.shipmode, s.comment
FROM (
    SELECT
        lower(to_hex(md5(to_utf8(concat(cast(d.orderkey AS varchar), '||', cast(d.partkey AS varchar), '||', cast(d.suppkey AS varchar), '||', cast(d.linenumber AS varchar)))))) AS link_lineitem_hk,
        p.load_date,
        lower(to_hex(md5(to_utf8(concat(coalesce(cast(CAST(d.quantity AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.extendedprice AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.discount AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(CAST(d.tax AS decimal(15, 2)) AS varchar), '<NULL>'), '||', coalesce(cast(d.returnflag AS varchar), '<NULL>'), '||', coalesce(cast(d.linestatus AS varchar), '<NULL>'), '||', coalesce(cast(d.shipdate AS varchar), '<NULL>'), '||', coalesce(cast(d.commitdate AS varchar), '<NULL>'), '||', coalesce(cast(d.receiptdate AS varchar), '<NULL>'), '||', coalesce(cast(d.shipinstruct AS varchar), '<NULL>'), '||', coalesce(cast(d.shipmode AS varchar), '<NULL>'), '||', coalesce(cast(d.comment AS varchar), '<NULL>')))))) AS hashdiff,
        p.record_source,
        CAST(d.quantity AS decimal(15, 2)) AS quantity,
        CAST(d.extendedprice AS decimal(15, 2)) AS extendedprice,
        CAST(d.discount AS decimal(15, 2)) AS discount,
        CAST(d.tax AS decimal(15, 2)) AS tax,
        d.returnflag AS returnflag,
        d.linestatus AS linestatus,
        d.shipdate AS shipdate,
        d.commitdate AS commitdate,
        d.receiptdate AS receiptdate,
        d.shipinstruct AS shipinstruct,
        d.shipmode AS shipmode,
        d.comment AS comment
    FROM postgresql.stg.delta_lineitem d
    CROSS JOIN postgresql.dds.load_params p
) s
LEFT JOIN (
    SELECT link_lineitem_hk, hashdiff
    FROM (
        SELECT
            link_lineitem_hk,
            hashdiff,
            row_number() OVER (PARTITION BY link_lineitem_hk ORDER BY load_date DESC) AS rn
        FROM postgresql.dds.sat_lineitem
    ) ranked
    WHERE rn = 1
) cur
    ON cur.link_lineitem_hk = s.link_lineitem_hk
WHERE cur.link_lineitem_hk IS NULL
   OR cur.hashdiff IS DISTINCT FROM s.hashdiff;

-- Контроль дня: дельта содержит только выбранную дату,
-- полные хабы не схлопнулись и не задвоились,
-- сателлиты не получили вторую версию тех же атрибутов.

SELECT
    p.business_date,
    (SELECT count(*) FROM postgresql.stg.delta_orders) AS delta_orders,
    (SELECT count(*) FROM tpch.tiny.orders o WHERE o.orderdate = p.business_date) AS source_orders,
    (SELECT count(*) FROM postgresql.stg.delta_orders d WHERE d.orderdate <> p.business_date) AS delta_orders_other_day,
    (SELECT count(*) FROM postgresql.dds.hub_order) AS hub_order,
    (SELECT count(*) FROM postgresql.dds.sat_order) AS sat_order,
    (SELECT count(*) FROM postgresql.dds.hub_customer) AS hub_customer,
    (SELECT count(*) FROM postgresql.dds.sat_customer) AS sat_customer,
    (SELECT count(*) FROM postgresql.dds.link_lineitem) AS link_lineitem,
    (SELECT count(*) FROM postgresql.dds.sat_lineitem) AS sat_lineitem
FROM postgresql.dds.load_params p;

-- Расхождения с источником после обеих загрузок. Ожидаются нули.

SELECT
    (SELECT count(*)
     FROM tpch.tiny.orders src
     JOIN postgresql.dds.hub_order h ON h.orderkey = src.orderkey
     JOIN postgresql.dds.sat_order s ON s.hub_order_hk = h.hub_order_hk
     WHERE s.totalprice <> CAST(src.totalprice AS decimal(15, 2))
        OR s.orderdate <> src.orderdate
        OR s.orderstatus <> src.orderstatus) AS order_attr_mismatch,
    (SELECT count(*)
     FROM tpch.tiny.orders src
     JOIN postgresql.dds.hub_order h ON h.orderkey = src.orderkey
     JOIN postgresql.dds.link_order_customer l ON l.hub_order_hk = h.hub_order_hk
     JOIN postgresql.dds.hub_customer c ON c.hub_customer_hk = l.hub_customer_hk
     WHERE c.custkey <> src.custkey) AS order_customer_mismatch,
    (SELECT count(*)
     FROM tpch.tiny.lineitem src
     JOIN postgresql.dds.hub_order ho ON ho.orderkey = src.orderkey
     JOIN postgresql.dds.link_lineitem l
       ON l.hub_order_hk = ho.hub_order_hk
      AND l.linenumber = src.linenumber
     JOIN postgresql.dds.hub_part hp ON hp.hub_part_hk = l.hub_part_hk
     JOIN postgresql.dds.hub_supplier hs ON hs.hub_supplier_hk = l.hub_supplier_hk
     WHERE hp.partkey <> src.partkey
        OR hs.suppkey <> src.suppkey) AS lineitem_key_mismatch,
    (SELECT count(*) FROM postgresql.stg.region) AS stg_region,
    (SELECT count(*) FROM tpch.tiny.region) AS src_region,
    (SELECT count(*) FROM postgresql.stg.lineitem) AS stg_lineitem,
    (SELECT count(*) FROM tpch.tiny.lineitem) AS src_lineitem;
