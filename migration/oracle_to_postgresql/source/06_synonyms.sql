whenever sqlerror exit failure rollback
set echo off feedback on

alter session set container = PDB1;

create public synonym exco_orders for exco.orders;

create synonym exco_rpt.customers       for exco.customers;
create synonym exco_rpt.orders          for exco.orders;
create synonym exco_rpt.customer_orders for exco.v_customer_orders;
create synonym exco_rpt.report          for exco.pkg_report;

exit
