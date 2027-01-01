SELECT name, city FROM customers WHERE city = 'New York'
SELECT id, total FROM orders WHERE total > 100 AND status != 'cancelled' ORDER BY total DESC LIMIT 4
SELECT COUNT(*) FROM orders WHERE status = 'lost'
SELECT COUNT(*), SUM(total), MIN(total), MAX(total) FROM orders
SELECT status, COUNT(*) FROM orders GROUP BY status
SELECT customer, SUM(total) FROM orders WHERE status = 'paid' GROUP BY customer ORDER BY SUM(total) DESC
SELECT customers.name, orders.id FROM customers JOIN orders ON customers.id = orders.customer WHERE orders.total < 60
SELECT customers.city, SUM(orders.total) FROM orders JOIN customers ON orders.customer = customers.id GROUP BY customers.city ORDER BY customers.city
SELECT name FROM customers ORDER BY name DESC LIMIT 3
SELECT customers.name, COUNT(*) FROM customers JOIN orders ON customers.id = orders.customer WHERE orders.status = 'paid' AND orders.total > 20 GROUP BY customers.name ORDER BY COUNT(*) DESC LIMIT 2
