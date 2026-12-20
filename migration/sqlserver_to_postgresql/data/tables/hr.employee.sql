\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.hr_employee;
CREATE FOREIGN TABLE src.hr_employee (
    employeeid integer,
    managerid integer,
    fullname text,
    jobtitle text,
    hiredate text,
    salary numeric,
    email text
) SERVER mssql_source OPTIONS (query 'SELECT EmployeeId AS [employeeid], ManagerId AS [managerid], CASE WHEN FullName IS NULL THEN NULL ELSE N''~'' + FullName END AS [fullname], CASE WHEN JobTitle IS NULL THEN NULL ELSE N''~'' + JobTitle END AS [jobtitle], CONVERT(char(10), HireDate, 23) AS [hiredate], Salary AS [salary], CASE WHEN Email IS NULL THEN NULL ELSE N''~'' + Email END AS [email] FROM HR.Employee');
TRUNCATE hr.employee;
INSERT INTO hr.employee (employeeid, managerid, fullname, jobtitle, hiredate, salary, email)
SELECT employeeid, managerid, substr(fullname, 2), substr(jobtitle, 2), hiredate::date, salary, substr(email, 2)
  FROM src.hr_employee;
