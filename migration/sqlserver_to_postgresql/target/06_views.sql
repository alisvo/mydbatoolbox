\set ON_ERROR_STOP on

CREATE OR REPLACE VIEW sales.vcustomerorders AS
SELECT c.customerid, c.customercode, c.name,
       CASE c.segment WHEN 'VIP' THEN 'Önemli' WHEN 'CORP' THEN 'Kurumsal' ELSE 'Bireysel' END AS segmenttr,
       coalesce(o.ordercnt, 0) AS ordercnt,
       coalesce(o.total, 0) AS totalspent,
       CASE WHEN c.email IS NULL OR c.email = '' THEN 'Yok' ELSE 'Var' END AS hasemail,
       dbo.fncustomertier(c.balance) AS tier
  FROM sales.customer c
  LEFT JOIN (SELECT customerid, count(*) AS ordercnt, sum(totalamount) AS total
               FROM sales."order" WHERE status <> 'CANCELLED' GROUP BY customerid) o
         ON o.customerid = c.customerid;

CREATE OR REPLACE VIEW sales.vordersummary AS
SELECT orderid, customerid, orderdate, totalamount,
       sum(totalamount) OVER (PARTITION BY customerid ORDER BY orderdate, orderid ROWS UNBOUNDED PRECEDING) AS runningtotal,
       row_number() OVER (PARTITION BY customerid ORDER BY orderdate DESC, orderid DESC) AS recencyrank,
       lag(orderdate) OVER (PARTITION BY customerid ORDER BY orderdate, orderid) AS prevorderdate,
       tsql.datediff('day', lag(orderdate) OVER (PARTITION BY customerid ORDER BY orderdate, orderid), orderdate) AS dayssinceprev
  FROM sales."order"
 WHERE status <> 'CANCELLED';

CREATE OR REPLACE VIEW sales.vrecentorders AS
SELECT orderid, customerid, orderdate, totalamount
  FROM sales."order"
 ORDER BY orderdate DESC, orderid DESC
 LIMIT 100;

CREATE OR REPLACE VIEW sales.vcustomercontact AS
SELECT c.customerid, c.name, c.email, c.phone, a.addressid, a.line1, a.city
  FROM sales.customer c
  JOIN sales.address a ON a.customerid = c.customerid AND a.addresstype = 'BILLING';

CREATE OR REPLACE VIEW inventory.vproductdetails AS
SELECT p.productid, p.sku, p.name,
       p.attributes ->> 'color' AS color,
       (p.attributes ->> 'warranty_months')::integer AS warrantymonths,
       (p.attributes #>> '{dims,w}')::integer AS width,
       (xpath('/spec/material/text()', p.specxml))[1]::text::varchar(30) AS material,
       ((xpath('/spec/voltage/text()', p.specxml))[1]::text)::integer AS voltage,
       octet_length(p.image) AS imagebytes
  FROM inventory.product p;

CREATE OR REPLACE VIEW inventory.vcategorytree AS
WITH RECURSIVE tree AS (
    SELECT categoryid, parentid, name, 1 AS depth, ('/' || name)::varchar(4000) AS path
      FROM inventory.category WHERE parentid IS NULL
    UNION ALL
    SELECT c.categoryid, c.parentid, c.name, t.depth + 1, (t.path || '/' || c.name)::varchar(4000)
      FROM inventory.category c JOIN tree t ON c.parentid = t.categoryid
)
SELECT t.categoryid, t.parentid, t.name, t.depth, t.path,
       '/' || replace(c.node::text, '.', '/') || '/' AS nodepath,
       public.nlevel(c.node) AS nodelevel,
       CASE WHEN EXISTS (SELECT 1 FROM inventory.category ch WHERE ch.parentid = t.categoryid) THEN 0 ELSE 1 END AS isleaf
  FROM tree t
  JOIN inventory.category c ON c.categoryid = t.categoryid;

CREATE OR REPLACE VIEW sales.vdailysales AS
SELECT orderdate::date AS salesday, channel, count(*) AS ordercnt, sum(totalamount) AS revenue
  FROM sales."order"
 WHERE status <> 'CANCELLED'
 GROUP BY orderdate::date, channel;

CREATE OR REPLACE FUNCTION sales.trg_customercontact_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = sales, pg_temp
AS $$
BEGIN
    UPDATE sales.customer SET email = NEW.email, phone = NEW.phone WHERE customerid = OLD.customerid;
    UPDATE sales.address SET line1 = NEW.line1, city = NEW.city WHERE addressid = OLD.addressid;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_customercontact_update INSTEAD OF UPDATE ON sales.vcustomercontact
FOR EACH ROW EXECUTE FUNCTION sales.trg_customercontact_update();

CREATE OR REPLACE VIEW dbo.cust AS SELECT * FROM sales.customer;
